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
