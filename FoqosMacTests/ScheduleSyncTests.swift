import Foundation
import XCTest

final class ScheduleSyncTests: XCTestCase {
  private var calendar: Calendar {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(identifier: "America/Edmonton")!
    return value
  }

  private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 11) -> Date {
    calendar.date(
      from: DateComponents(year: 2025, month: month, day: day, hour: hour, minute: minute))!
  }

  private func entry(
    _ id: String, _ start: Int, _ end: Int, days: [Int] = [2], minute: Int = 0,
    eligible: Date = .distantPast
  ) -> ScheduleSyncRecord.Entry {
    .init(
      profileId: UUID(uuidString: id)!, profileName: id, domains: ["example.com"],
      domainMode: .block, weekdays: days, startHour: start, startMinute: minute,
      endHour: end, endMinute: 0, eligibleAfter: eligible)
  }

  private let a = "00000000-0000-0000-0000-000000000001"
  private let b = "00000000-0000-0000-0000-000000000002"

  private func schedules(_ entries: [ScheduleSyncRecord.Entry]) -> ScheduleSyncRecord {
    .init(timeZoneIdentifier: "America/Edmonton", entries: entries)
  }

  private func phone(
    _ state: ActiveProfileSyncRecord.State, end: Date? = nil,
    stopped: Date? = nil, start: Date? = nil
  ) -> ActiveProfileSyncRecord {
    .init(
      profileId: UUID(uuidString: b), profileName: "Phone", sessionId: nil,
      domains: ["phone.com"], domainMode: .block, state: state, updatedAt: date(3, 8),
      endsAt: date(3, 8), scheduledEndsAt: end, stoppedAt: stopped, scheduledStartsAt: start)
  }

  func testPhonePriorityStopsAndOverlapReplacement() {
    let rules = schedules([entry(a, 9, 12), entry(b, 10, 11)])
    for state in [ActiveProfileSyncRecord.State.active, .paused, .breakActive] {
      let resolved = MacBlockingPolicy.resolve(
        record: phone(state), schedules: rules, at: date(3, 10, 30))
      XCTAssertEqual(resolved.record?.profileName, "Phone")
      XCTAssertFalse(resolved.isMacScheduleActive)
    }
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 9, 30)).record?
        .profileId, UUID(uuidString: a))
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 10, 30)).record?
        .profileId, UUID(uuidString: b))
    XCTAssertNil(
      MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 11, 30)).record)
    XCTAssertFalse(
      MacBlockingPolicy.resolve(
        record: phone(.inactive, stopped: date(3, 9, 30)), schedules: schedules([entry(a, 9, 12)]),
        at: date(3, 10)
      ).isMacScheduleActive)
    XCTAssertTrue(
      MacBlockingPolicy.resolve(
        record: phone(.inactive, stopped: date(3, 8)), schedules: schedules([entry(a, 9, 12)]),
        at: date(3, 10)
      ).isMacScheduleActive)
    XCTAssertFalse(
      MacBlockingPolicy.resolve(
        record: phone(.paused, end: date(3, 10, 15)), schedules: rules, at: date(3, 10, 30)
      ).isMacScheduleActive)
  }

  func testWeekdaysOvernightFullDayEligibilityAndTie() {
    let overnight = schedules([entry(a, 22, 6)])
    XCTAssertEqual(overnight.current(at: date(4, 2), after: nil)?.end, date(4, 6))
    XCTAssertNil(overnight.current(at: date(5, 2), after: nil))
    XCTAssertEqual(schedules([entry(a, 9, 9)]).current(at: date(4, 8), after: nil)?.end, date(4, 9))
    XCTAssertNil(
      schedules([entry(a, 9, 12, eligible: date(3, 9).addingTimeInterval(1))]).current(
        at: date(3, 10), after: nil))
    XCTAssertNotNil(
      schedules([entry(a, 9, 12, eligible: date(3, 9))]).current(at: date(3, 10), after: nil))
    XCTAssertEqual(
      schedules([entry(b, 9, 12), entry(a, 9, 12)]).current(at: date(3, 10), after: nil)?.entry
        .profileId, UUID(uuidString: a))
    XCTAssertNil(schedules([]).current(at: date(3, 10), after: nil))
  }

  func testConsumedOrderSurvivesRoundTripWithoutRestoringEarlierOrEqualStarts() throws {
    let winner = ScheduleSyncRecord.OrderKey(start: date(3, 10), profileId: UUID(uuidString: a)!)
    let older = entry(b, 9, 17)
    let equalLoser = entry(b, 10, 17)
    let retainedWinner = entry(a, 10, 11)
    for remaining in [[older], [equalLoser], [older, equalLoser]] {
      let feed = ScheduleSyncRecord(
        timeZoneIdentifier: calendar.timeZone.identifier,
        entries: remaining, consumedOrder: winner)
      let decoded = try JSONDecoder().decode(
        ScheduleSyncRecord.self, from: JSONEncoder().encode(feed))
      XCTAssertNil(
        MacBlockingPolicy.resolve(record: nil, schedules: decoded, at: date(3, 11, 30)).record)
    }
    let activeWinner = ScheduleSyncRecord(
      timeZoneIdentifier: calendar.timeZone.identifier,
      entries: [older, retainedWinner], consumedOrder: winner)
    XCTAssertEqual(
      activeWinner.current(at: date(3, 10, 30), after: nil)?.entry.profileId, UUID(uuidString: a))
    let later = ScheduleSyncRecord(
      timeZoneIdentifier: calendar.timeZone.identifier,
      entries: [older, entry(b, 12, 14)], consumedOrder: winner)
    XCTAssertEqual(
      later.current(at: date(3, 12, 30), after: nil)?.entry.profileId, UUID(uuidString: b))
    XCTAssertFalse(
      MacBlockingPolicy.resolve(
        record: phone(.inactive, stopped: date(3, 12, 15)),
        schedules: later, at: date(3, 12, 30)
      ).isMacScheduleActive)
  }

  func testFutureAndStaleConsumedOrderCannotSuppressCurrentStart() {
    let future = ScheduleSyncRecord.OrderKey(start: date(3, 12), profileId: UUID(uuidString: a)!)
    let old = ScheduleSyncRecord.OrderKey(start: date(1, 9), profileId: UUID(uuidString: a)!)
    for floor in [future, old] {
      let feed = ScheduleSyncRecord(
        timeZoneIdentifier: calendar.timeZone.identifier,
        entries: [entry(b, 9, 17)], consumedOrder: floor)
      XCTAssertEqual(
        feed.current(at: date(3, 10), after: nil)?.entry.profileId, UUID(uuidString: b))
    }
  }

  func testConsumedOrderHorizonUsesCalendarAcrossDST() {
    let fall = ScheduleSyncRecord.OrderKey(start: date(1, 22), profileId: UUID(uuidString: a)!)
    let feed = ScheduleSyncRecord(
      timeZoneIdentifier: calendar.timeZone.identifier,
      entries: [entry(b, 22, 23, days: [7])], consumedOrder: fall)
    XCTAssertEqual(feed.applicableOrder(at: date(2, 21)), fall)
    XCTAssertNil(feed.applicableOrder(at: date(3, 0)))
  }

  func testDaylightSavingAndPhoneTimeZone() {
    let gap = schedules([entry(a, 2, 5, days: [1], minute: 30)])
    XCTAssertEqual(gap.current(at: date(9, 4, month: 3), after: nil)?.start, date(9, 3, month: 3))
    let fold = schedules([entry(a, 1, 3, days: [1], minute: 30)])
    let occurrences = fold.occurrences(around: date(2, 2), after: nil).filter {
      calendar.isDate($0.start, inSameDayAs: date(2, 2))
    }
    XCTAssertEqual(occurrences.count, 1)
    XCTAssertEqual(occurrences.first?.start, date(2, 1, 30))
  }

  func testEligibilityThresholdRoundTripsAtBothBoundaries() throws {
    let start = date(3, 9)
    let cooldownBase = start.addingTimeInterval(-900)
    let threshold = ScheduleDateMath.eligibleStartThreshold(
      updatedAt: cooldownBase, profileCreatedAt: cooldownBase, registeredAt: nil)
    let cooldownRules = schedules([entry(a, 9, 12, eligible: threshold)])
    let decoded = try JSONDecoder().decode(
      ScheduleSyncRecord.self, from: JSONEncoder().encode(cooldownRules))
    XCTAssertEqual(decoded.entries.first?.eligibleAfter, threshold)
    XCTAssertNil(decoded.current(at: date(3, 10), after: nil))
    let registrationRules = schedules([entry(a, 9, 12, eligible: start)])
    let registration = try JSONDecoder().decode(
      ScheduleSyncRecord.self, from: JSONEncoder().encode(registrationRules))
    XCTAssertNotNil(registration.current(at: date(3, 10), after: nil))
  }

  func testExpiredScheduledPhoneAllowsOnlyLaterStarts() {
    let earlier = entry(a, 8, 14)
    let later = entry(b, 10, 14)
    let record = phone(.active, end: date(3, 12), start: date(3, 9))
    let result = MacBlockingPolicy.resolve(
      record: record, schedules: schedules([earlier, later]), at: date(3, 12))
    XCTAssertEqual(result.record?.profileId, UUID(uuidString: b))
    XCTAssertTrue(result.isMacScheduleActive)
    XCTAssertFalse(
      MacBlockingPolicy.resolve(record: record, schedules: schedules([earlier]), at: date(3, 12))
        .isMacScheduleActive)
    let legacy = phone(.active, end: date(3, 12))
    XCTAssertFalse(
      MacBlockingPolicy.resolve(record: legacy, schedules: schedules([later]), at: date(3, 12))
        .isMacScheduleActive)
    let stopped = phone(.active, end: date(3, 12), stopped: date(3, 11), start: date(3, 9))
    XCTAssertFalse(
      MacBlockingPolicy.resolve(record: stopped, schedules: schedules([later]), at: date(3, 12))
        .isMacScheduleActive)
  }

  func testVersionedEnvelopeRejectsUnknownVersionWithoutChangingPhoneState() throws {
    let data = try JSONEncoder().encode(schedules([entry(a, 9, 12)]))
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(object["version"] as? Int, ScheduleSyncRecord.currentVersion)
    object["version"] = 999
    let unknown = try JSONSerialization.data(withJSONObject: object)
    XCTAssertThrowsError(try JSONDecoder().decode(ScheduleSyncRecord.self, from: unknown))
    let decoded = try? JSONDecoder().decode(ScheduleSyncRecord.self, from: unknown)
    let activePhone = phone(.active)
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: activePhone, schedules: decoded, at: date(3, 10)).record,
      activePhone)
    object.removeValue(forKey: "version")
    let legacy = try JSONDecoder().decode(
      ScheduleSyncRecord.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(legacy.consumedOrder)
  }

  func testScheduledExpiryAndOldPayloads() throws {
    let end = date(3, 11)
    let rules = FilterRules(
      isEnabled: false, domains: ["example.com"], resumeAt: end, scheduledEndsAt: end)
    XCTAssertEqual(rules.effective(at: end), .disabled)
    let legacy = try JSONDecoder().decode(
      ActiveProfileSyncRecord.self, from: Data("{\"state\":\"active\",\"updatedAt\":0}".utf8))
    XCTAssertEqual(MacBlockingPolicy.effectiveState(for: legacy, at: end), .active)
    XCTAssertNil(legacy.scheduledStartsAt)
    XCTAssertNil(
      try JSONDecoder().decode(
        FilterRules.self, from: Data("{\"isEnabled\":false,\"domains\":[]}".utf8)
      ).scheduledEndsAt)
    XCTAssertEqual(
      MacBlockingPolicy.effectiveState(for: phone(.paused, end: end), at: end), .inactive)
  }

  func testQuitLockUsesResolvedScheduleAndExpires() {
    let rules = schedules([entry(a, 9, 12)])
    let during = MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 10))
    let ended = MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 12))
    XCTAssertTrue(
      MacQuitPolicy.isLocked(MacBlockingPolicy.effectiveState(for: during.record, at: date(3, 10))))
    XCTAssertFalse(
      MacQuitPolicy.isLocked(MacBlockingPolicy.effectiveState(for: ended.record, at: date(3, 12))))
  }

  func testTransitionsAndPhoneRecordRecovery() throws {
    let rules = schedules([entry(a, 9, 12), entry(b, 10, 11)])
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 8)).nextTransition,
      date(3, 9))
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: nil, schedules: rules, at: date(3, 9, 30)).nextTransition,
      date(3, 10))
    let malformed = try? JSONDecoder().decode(ActiveProfileSyncRecord.self, from: Data("{}".utf8))
    XCTAssertTrue(
      MacBlockingPolicy.resolve(record: malformed, schedules: rules, at: date(3, 9, 30))
        .isMacScheduleActive)
    XCTAssertFalse(
      MacBlockingPolicy.resolve(
        record: phone(.inactive, stopped: date(3, 9, 15)), schedules: rules, at: date(3, 9, 30)
      ).isMacScheduleActive)
    let activePhone = phone(.active)
    XCTAssertEqual(
      MacBlockingPolicy.resolve(record: activePhone, schedules: nil, at: date(3, 10)).record,
      activePhone)
  }

  func testInvalidEntriesAndUnknownZone() throws {
    let valid = entry(a, 9, 12)
    let invalid = entry(b, 25, 12)
    let constructed = schedules([valid, invalid])
    XCTAssertEqual(constructed.entries, [valid])
    XCTAssertEqual(constructed.invalidEntryCount, 1)
    let encoded = try JSONEncoder().encode(schedules([valid]))
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let original = try XCTUnwrap((json["entries"] as? [[String: Any]])?.first)
    var brokenEntries: [[String: Any]] = []
    for (key, value) in [
      ("startHour", 25), ("startMinute", 60), ("endHour", -1), ("endMinute", -1),
    ] {
      var broken = original
      broken[key] = value
      brokenEntries.append(broken)
    }
    var weekday = original
    weekday["weekdays"] = [8]
    brokenEntries.append(weekday)
    weekday["weekdays"] = []
    brokenEntries.append(weekday)
    var missing = original
    missing.removeValue(forKey: "profileName")
    brokenEntries.append(missing)
    json["entries"] = [original] + brokenEntries
    let partial = try JSONDecoder().decode(
      ScheduleSyncRecord.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(partial.entries, [valid])
    XCTAssertEqual(partial.invalidEntryCount, 7)
    XCTAssertNil(
      ScheduleSyncRecord(timeZoneIdentifier: "invalid", entries: [valid]).current(
        at: date(3, 10), after: nil))
  }
}
