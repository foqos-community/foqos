import Foundation
import XCTest

final class MacBlockingPolicyTests: XCTestCase {
  func testMissingRecordDisablesRules() {
    let decision = MacBlockingPolicy.decision(for: nil)
    XCTAssertEqual(decision.rules, .disabled)
    XCTAssertEqual(decision.reason, .noReadableRecord)
  }

  func testEveryStateAndModeUsesExistingPriority() {
    for state in [ActiveProfileSyncRecord.State.active, .inactive, .paused, .breakActive] {
      for mode in [ActiveProfileSyncRecord.DomainMode.block, .allowOnly] {
        let decision = MacBlockingPolicy.decision(for: record(state: state, mode: mode))
        if state != .active {
          XCTAssertEqual(decision.rules, .disabled)
          XCTAssertEqual(decision.reason, .profileNotActive)
        } else if mode == .allowOnly {
          XCTAssertEqual(decision.rules, .disabled)
          XCTAssertEqual(decision.reason, .allowModeUnsupportedOnMac)
        } else {
          XCTAssertEqual(decision.rules, FilterRules(isEnabled: true, domains: ["example.com"]))
          XCTAssertEqual(decision.reason, .activeBlockProfile)
        }
      }
    }
  }

  func testActiveBlockNormalizesAndDeduplicatesDomains() {
    let decision = MacBlockingPolicy.decision(
      for: record(
        state: .active, mode: .block, domains: [" B.Example.", "example.com", "EXAMPLE.COM", " "])
    )
    XCTAssertTrue(decision.rules.isEnabled)
    XCTAssertEqual(decision.rules.domains, ["b.example", "example.com"])
    XCTAssertEqual(decision.reason, .activeBlockProfile)
  }

  func testEmptyDomainsAndAllowModePriority() {
    for domains in [[], ["  ", "."]] {
      let block = MacBlockingPolicy.decision(
        for: record(state: .active, mode: .block, domains: domains))
      XCTAssertEqual(block.rules, .disabled)
      XCTAssertEqual(block.reason, .noExplicitDomains)
      let allow = MacBlockingPolicy.decision(
        for: record(state: .active, mode: .allowOnly, domains: domains))
      XCTAssertEqual(allow.rules, .disabled)
      XCTAssertEqual(allow.reason, .allowModeUnsupportedOnMac)
    }
  }

  func testDiagnosticReasonStringsStayStable() {
    XCTAssertEqual(MacBlockingPolicy.Reason.noReadableRecord.rawValue, "no_readable_record")
    XCTAssertEqual(MacBlockingPolicy.Reason.profileNotActive.rawValue, "profile_not_active")
    XCTAssertEqual(
      MacBlockingPolicy.Reason.allowModeUnsupportedOnMac.rawValue, "allow_mode_unsupported_on_mac")
    XCTAssertEqual(MacBlockingPolicy.Reason.noExplicitDomains.rawValue, "no_explicit_domains")
    XCTAssertEqual(MacBlockingPolicy.Reason.activeBlockProfile.rawValue, "active_block_profile")
  }

  func testDeadlinesResumeAtEqualityWithoutEndingSessions() throws {
    let deadline = Date(timeIntervalSince1970: 1_000)
    for state in [ActiveProfileSyncRecord.State.paused, .breakActive] {
      let record = ActiveProfileSyncRecord(
        profileId: nil, profileName: nil, sessionId: nil, domains: ["example.com"],
        domainMode: .block, state: state, updatedAt: deadline,
        endsAt: deadline.addingTimeInterval(-100),
        pauseEndsAt: state == .paused ? deadline : nil,
        breakEndsAt: state == .breakActive ? deadline : nil)
      let before = MacBlockingPolicy.decision(for: record, at: deadline.addingTimeInterval(-1))
      XCTAssertFalse(before.rules.isEnabled)
      XCTAssertEqual(before.rules.domains, ["example.com"])
      XCTAssertFalse(before.rules.effective(at: deadline.addingTimeInterval(-1)).isEnabled)
      XCTAssertTrue(before.rules.effective(at: deadline).isEnabled)
      XCTAssertEqual(MacBlockingPolicy.effectiveState(for: record, at: deadline), .active)
      XCTAssertTrue(MacBlockingPolicy.decision(for: record, at: deadline).rules.isEnabled)
      XCTAssertTrue(
        MacBlockingPolicy.decision(for: record, at: deadline.addingTimeInterval(1)).rules.isEnabled)
      let roundTrip = try JSONDecoder().decode(
        FilterRules.self, from: JSONEncoder().encode(before.rules))
      XCTAssertEqual(roundTrip, before.rules)
    }
  }

  func testLegacyAndDomainIndependentState() throws {
    let data = Data("{\"isEnabled\":false,\"domains\":[\"example.com\"]}".utf8)
    XCTAssertNil(try JSONDecoder().decode(FilterRules.self, from: data).resumeAt)
    let deadline = Date(timeIntervalSince1970: 1_000)
    for mode in [ActiveProfileSyncRecord.DomainMode.block, .allowOnly] {
      let record = ActiveProfileSyncRecord(
        profileId: nil, profileName: nil, sessionId: nil, domains: [], domainMode: mode,
        state: .paused, updatedAt: deadline, pauseEndsAt: deadline)
      XCTAssertEqual(MacBlockingPolicy.effectiveState(for: record, at: deadline), .active)
      XCTAssertFalse(MacBlockingPolicy.decision(for: record, at: deadline).rules.isEnabled)
    }
    let old = Data("{\"state\":\"paused\",\"updatedAt\":0}".utf8)
    let record = try JSONDecoder().decode(ActiveProfileSyncRecord.self, from: old)
    XCTAssertEqual(MacBlockingPolicy.effectiveState(for: record, at: deadline), .paused)
  }

  func testSessionPresentationDeadlinesAndHints() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    func fixture(
      _ state: ActiveProfileSyncRecord.State, _ id: String?, pause: Date? = nil,
      end: Date? = nil
    ) -> ActiveProfileSyncRecord {
      ActiveProfileSyncRecord(
        profileId: nil, profileName: "Focus", sessionId: "1", domains: [],
        domainMode: .block, state: state, updatedAt: now, endsAt: end,
        pauseEndsAt: pause, blockingStrategyId: id)
    }
    let later = now.addingTimeInterval(60)
    let pause = try XCTUnwrap(
      MacSessionStatus(
        record: fixture(
          .paused, "NFCPauseTimerBlockingStrategy", pause: later, end: now.addingTimeInterval(120)),
        at: now))
    XCTAssertEqual(pause.countdownTarget, later)
    XCTAssertEqual(pause.resumesAt, later)
    XCTAssertTrue(pause.hint.contains("again to end"))
    let resumed = try XCTUnwrap(
      MacSessionStatus(
        record: fixture(.paused, "NFCPauseTimerBlockingStrategy", pause: later, end: later),
        at: later))
    XCTAssertNil(resumed.countdownTarget)
    XCTAssertTrue(resumed.isWaiting)
    XCTAssertTrue(resumed.hint.contains("to pause"))
    let timer = try XCTUnwrap(
      MacSessionStatus(record: fixture(.active, "QRTimerBlockingStrategy", end: later), at: now))
    XCTAssertTrue(timer.isLocked)
    XCTAssertTrue(timer.hint.contains("end early"))
    let unknown = try XCTUnwrap(
      MacSessionStatus(record: fixture(.active, "NFCFutureStrategy"), at: now))
    XCTAssertFalse(unknown.isLocked)
    XCTAssertEqual(unknown.hint, "End the session on your iPhone.")
    XCTAssertNil(MacSessionStatus(record: fixture(.inactive, nil), at: now))
    let old = try JSONDecoder().decode(
      ActiveProfileSyncRecord.self, from: Data("{\"state\":\"active\",\"updatedAt\":0}".utf8))
    XCTAssertNil(old.blockingStrategyId)
    let roundTrip = try JSONDecoder().decode(
      ActiveProfileSyncRecord.self, from: JSONEncoder().encode(fixture(.active, "future-id")))
    XCTAssertEqual(roundTrip.blockingStrategyId, "future-id")
  }

  func testBreakDeadlineAndStrategyFixtures() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let deadline = now.addingTimeInterval(60)
    let cases: [(String?, String, Bool)] = [
      ("NFCBlockingStrategy", "NFC tag", true),
      ("QRCodeBlockingStrategy", "QR code", true),
      ("NFCSoftUnblockBlockingStrategy", "NFC tag", true),
      ("QRSoftUnblockBlockingStrategy", "QR code", true),
      ("QRPauseTimerBlockingStrategy", "to pause", true),
      ("ManualBlockingStrategy", "iPhone", false),
      (nil, "iPhone", false),
    ]
    for (id, hint, locked) in cases {
      let record = ActiveProfileSyncRecord(
        profileId: nil, profileName: nil, sessionId: nil, domains: [], domainMode: .block,
        state: .breakActive, updatedAt: now, endsAt: deadline.addingTimeInterval(60),
        breakEndsAt: deadline, blockingStrategyId: id)
      let status = try XCTUnwrap(MacSessionStatus(record: record, at: now))
      XCTAssertEqual(status.countdownTarget, deadline)
      XCTAssertEqual(status.resumesAt, deadline)
      XCTAssertEqual(status.isLocked, locked)
      XCTAssertTrue(status.hint.contains(hint))
      XCTAssertEqual(MacSessionStatus(record: record, at: deadline)?.state, .active)
    }
  }

  func testCountdownFormatting() {
    let now = Date(timeIntervalSince1970: 1_000)
    for (seconds, expected) in [
      (-1, "0:00"), (0, "0:00"), (59, "0:59"), (3599, "59:59"), (3600, "1:00:00"),
    ] {
      XCTAssertEqual(
        MacSessionStatus.countdownText(until: now.addingTimeInterval(Double(seconds)), now: now),
        expected)
    }
  }

  private func record(
    state: ActiveProfileSyncRecord.State,
    mode: ActiveProfileSyncRecord.DomainMode,
    domains: [String] = ["example.com"]
  ) -> ActiveProfileSyncRecord {
    ActiveProfileSyncRecord(
      profileId: nil, profileName: nil, sessionId: nil, domains: domains,
      domainMode: mode, state: state, updatedAt: Date(timeIntervalSince1970: 0)
    )
  }
}
