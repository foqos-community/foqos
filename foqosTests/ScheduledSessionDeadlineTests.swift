import XCTest

@testable import foqos

final class ScheduledSessionDeadlineTests: XCTestCase {
  func testGivenLateScheduleStart_WhenCalculatingDeadline_ThenUseConfiguredEnd() {
    let session = makeSession(startHour: 9, endHour: 10, actualStartHour: 9, minute: 7)
    let expected = date(hour: 10)
    XCTAssertEqual(SessionTimeCalculator.expectedSessionEndTime(for: session), expected)
    XCTAssertEqual(SessionTimeCalculator.scheduledEndTime(for: session), expected)
    XCTAssertEqual(LiveActivityManager.makeContentState(for: session).timer.endTime, expected)
    XCTAssertEqual(WidgetSessionInfo(session: session).focusTimer.endTime, expected)
  }

  func testGivenOvernightSchedule_WhenStartedBeforeOrAfterMidnight_ThenUseSameEnd() {
    for (hour, day) in [(22, 14), (23, 14), (0, 15), (2, 15)] {
      let session = makeSession(startHour: 22, endHour: 6, actualStartHour: hour, day: day)
      XCTAssertEqual(
        SessionTimeCalculator.expectedSessionEndTime(for: session), date(hour: 6, day: 15))
      XCTAssertEqual(session.blockedProfile.schedule?.totalDurationInSeconds, 8 * 60 * 60)
    }
  }

  func testGivenFullDaySchedule_WhenCalculatingDeadline_ThenEndIsNextDay() {
    let session = makeSession(startHour: 9, endHour: 9, actualStartHour: 9)
    XCTAssertEqual(
      SessionTimeCalculator.expectedSessionEndTime(for: session), date(hour: 9, day: 15))
    XCTAssertEqual(session.blockedProfile.schedule?.totalDurationInSeconds, 24 * 60 * 60)
  }

  func testGivenManualStartOnScheduledProfile_WhenCalculatingDeadline_ThenKeepStrategyBehavior() {
    let session = makeSession(startHour: 9, endHour: 10, actualStartHour: 9)
    session.tag = ManualBlockingStrategy.id
    XCTAssertNil(SessionTimeCalculator.expectedSessionEndTime(for: session))
    session.tag = UUID().uuidString
    XCTAssertNil(SessionTimeCalculator.expectedSessionEndTime(for: session))
    session.blockedProfile.blockingStrategyId = QRTimerBlockingStrategy.id
    session.blockedProfile.strategyData = StrategyTimerData.toData(
      from: StrategyTimerData(durationInMinutes: 30, hideStopButton: false))
    XCTAssertEqual(
      SessionTimeCalculator.expectedSessionEndTime(for: session),
      session.startTime.addingTimeInterval(30 * 60))
  }

  func testGivenOvernightScheduleAcrossDaylightSaving_WhenCalculatingDeadline_ThenUseLocalClock() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Edmonton")!
    let schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 22, startMinute: 0, endHour: 6, endMinute: 0)
    // Historical transitions keep this independent of future timezone rule changes.
    for (month, day, hours) in [(3, 8, 7), (11, 1, 9)] {
      let start = calendar.date(from: DateComponents(year: 2025, month: month, day: day, hour: 22))!
      let end = schedule.endDate(forSessionStartingAt: start, calendar: calendar)!
      XCTAssertEqual(calendar.component(.hour, from: end), 6)
      XCTAssertEqual(end.timeIntervalSince(start), TimeInterval(hours * 60 * 60))
    }
  }

  func testSharedEndMatchesScheduleForLateOvernightFullDayAndDST() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Edmonton")!
    for (month, day, startHour, endHour, actualHour, minute) in [
      (11, 14, 9, 10, 9, 7), (11, 15, 22, 6, 2, 0),
      (11, 14, 9, 9, 9, 0), (3, 8, 22, 6, 22, 0), (11, 1, 22, 6, 22, 0),
    ] {
      let start = calendar.date(
        from: DateComponents(
          year: 2025, month: month, day: day,
          hour: actualHour, minute: minute))!
      let schedule = BlockedProfileSchedule(
        days: [.saturday], startHour: startHour, startMinute: 0,
        endHour: endHour, endMinute: 0)
      let entry = ScheduleSyncRecord.Entry(
        profileId: UUID(), profileName: "Fixture", domains: [], domainMode: .block,
        weekdays: [7], startHour: startHour, startMinute: 0, endHour: endHour,
        endMinute: 0, eligibleAfter: .distantPast)
      XCTAssertEqual(
        entry.endDate(for: start, calendar: calendar),
        schedule.endDate(forSessionStartingAt: start, calendar: calendar))
    }
  }

  func testSchedulePublicationIncludesSyncedProfilesAndStopMarkerIsStable() {
    let profile = BlockedProfiles(name: "Fixture", blockingStrategyId: ManualBlockingStrategy.id)
    profile.enableMacSync = true
    profile.schedule = BlockedProfileSchedule(
      days: [.monday], startHour: 9, startMinute: 0,
      endHour: 17, endMinute: 0)
    var snapshot = BlockedProfiles.getSnapshot(for: profile)
    snapshot.domains = []
    snapshot.enableAllowModeDomains = true
    let valid = ActiveProfileSyncStore.scheduleRecord(profiles: [snapshot], timeZone: .gmt)
    XCTAssertEqual(valid.entries.count, 1)
    XCTAssertEqual(valid.entries.first?.domainMode, .allowOnly)
    snapshot.enableMacSync = false
    XCTAssertTrue(
      ActiveProfileSyncStore.scheduleRecord(profiles: [snapshot], timeZone: .gmt).entries.isEmpty)
    snapshot.enableMacSync = true
    snapshot.schedule?.days = []
    XCTAssertTrue(
      ActiveProfileSyncStore.scheduleRecord(profiles: [snapshot], timeZone: .gmt).entries.isEmpty)

    let start = Date(timeIntervalSince1970: 100)
    let active = ActiveProfileSyncRecord(
      profileId: nil, profileName: nil, sessionId: nil,
      domains: [], domainMode: .block, state: .active, updatedAt: start)
    let stop = ActiveProfileSyncStore.record(
      session: nil, profile: nil, at: start.addingTimeInterval(10), previous: active)
    XCTAssertEqual(stop.stoppedAt, start.addingTimeInterval(10))
    let republish = ActiveProfileSyncStore.record(
      session: nil, profile: nil, at: start.addingTimeInterval(20), previous: stop)
    XCTAssertEqual(republish.stoppedAt, stop.stoppedAt)
  }

  func testEligibilityBoundaryMatchesRegistrationAndCooldown() {
    let base = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let registration = base.addingTimeInterval(1800)
    let threshold = ScheduleDateMath.eligibleStartThreshold(
      updatedAt: base, profileCreatedAt: base, registeredAt: registration)
    XCTAssertEqual(threshold, registration)
    XCTAssertTrue(ScheduleDateMath.isEligible(registration, threshold: threshold))
    let cooldown = ScheduleDateMath.eligibleStartThreshold(
      updatedAt: base, profileCreatedAt: base, registeredAt: nil)
    XCTAssertFalse(ScheduleDateMath.isEligible(base.addingTimeInterval(900), threshold: cooldown))
    XCTAssertTrue(ScheduleDateMath.isEligible(cooldown, threshold: cooldown))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let monday = calendar.date(from: DateComponents(year: 2025, month: 11, day: 3, hour: 9))!
    let schedule = BlockedProfileSchedule(
      days: [.monday], startHour: 9, startMinute: 0,
      endHour: 17, endMinute: 0, updatedAt: monday.addingTimeInterval(-3600), registeredAt: monday)
    XCTAssertTrue(
      schedule.isEligibleStart(
        monday, profileCreatedAt: monday.addingTimeInterval(-7200), calendar: calendar))
  }

  func testRepublishKeepsEligibilityForRenameAndRecomputesForRealChanges() throws {
    let profile = BlockedProfiles(name: "Work", blockingStrategyId: ManualBlockingStrategy.id)
    profile.enableMacSync = true
    let start = date(hour: 9)
    profile.createdAt = start.addingTimeInterval(-7200)
    profile.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0,
      updatedAt: start.addingTimeInterval(-3600))
    var snapshot = BlockedProfiles.getSnapshot(for: profile)
    let first = ActiveProfileSyncStore.scheduleRecord(profiles: [snapshot], timeZone: .current)
    XCTAssertNotNil(first.current(at: start.addingTimeInterval(1800), after: nil))
    var beforeStart = snapshot
    beforeStart.name = "Before start"
    beforeStart.schedule?.updatedAt = start.addingTimeInterval(-300)
    beforeStart.schedule?.registeredAt = start.addingTimeInterval(-300)
    let before = ActiveProfileSyncStore.scheduleRecord(
      profiles: [beforeStart], timeZone: .current, previous: first,
      at: start.addingTimeInterval(-300))
    XCTAssertNil(before.current(at: start.addingTimeInterval(60), after: nil))
    XCTAssertNotEqual(before.entries.first?.eligibleAfter, first.entries.first?.eligibleAfter)

    let other = BlockedProfiles(name: "Later", blockingStrategyId: ManualBlockingStrategy.id)
    other.enableMacSync = true
    other.createdAt = start.addingTimeInterval(-7200)
    other.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 10, startMinute: 0,
      endHour: 16, endMinute: 0, updatedAt: start.addingTimeInterval(-3600))
    let combined = ActiveProfileSyncStore.scheduleRecord(
      profiles: [snapshot, BlockedProfiles.getSnapshot(for: other)], timeZone: .current)
    var earlierEdit = snapshot
    earlierEdit.schedule?.updatedAt = start.addingTimeInterval(5400)
    earlierEdit.schedule?.registeredAt = start.addingTimeInterval(5400)
    let editedWhileOtherRuns = ActiveProfileSyncStore.scheduleRecord(
      profiles: [earlierEdit, BlockedProfiles.getSnapshot(for: other)], timeZone: .current,
      previous: combined, at: start.addingTimeInterval(5400))
    XCTAssertNotEqual(
      editedWhileOtherRuns.entries.first { $0.profileId == snapshot.id }?.eligibleAfter,
      combined.entries.first { $0.profileId == snapshot.id }?.eligibleAfter)

    snapshot.name = "Renamed"
    snapshot.domains = ["new.example"]
    snapshot.schedule?.updatedAt = start.addingTimeInterval(1800)
    snapshot.schedule?.registeredAt = start.addingTimeInterval(1800)
    let renamed = ActiveProfileSyncStore.scheduleRecord(
      profiles: [snapshot], timeZone: .current, previous: first, at: start.addingTimeInterval(1800))
    XCTAssertEqual(renamed.entries.first?.eligibleAfter, first.entries.first?.eligibleAfter)
    XCTAssertEqual(
      renamed.current(at: start.addingTimeInterval(1800), after: nil)?.entry.profileName, "Renamed")
    XCTAssertEqual(renamed.entries.first?.domains, ["new.example"])
    snapshot.schedule?.endHour = 16
    let changed = ActiveProfileSyncStore.scheduleRecord(
      profiles: [snapshot], timeZone: .current, previous: renamed,
      at: start.addingTimeInterval(1800))
    XCTAssertNil(changed.current(at: start.addingTimeInterval(1800), after: nil))
    let deleted = ActiveProfileSyncStore.scheduleRecord(
      profiles: [], timeZone: .current, previous: renamed, at: start.addingTimeInterval(1800))
    XCTAssertNil(deleted.current(at: start.addingTimeInterval(1800), after: nil))
    let readded = ActiveProfileSyncStore.scheduleRecord(
      profiles: [snapshot], timeZone: .current, previous: deleted,
      at: start.addingTimeInterval(1800))
    XCTAssertNil(readded.current(at: start.addingTimeInterval(1800), after: nil))
    let zoneChange = ActiveProfileSyncStore.scheduleRecord(
      profiles: [snapshot], timeZone: TimeZone(secondsFromGMT: 3600)!, previous: renamed,
      at: start.addingTimeInterval(1800))
    XCTAssertNotEqual(zoneChange.entries.first?.eligibleAfter, renamed.entries.first?.eligibleAfter)
  }

  func testClonedScheduleUsesScheduleCooldownAndCreationRegistrationBounds() {
    let start = date(hour: 9)
    let profile = BlockedProfiles(
      name: "Clone", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    profile.createdAt = start.addingTimeInterval(-300)
    profile.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0,
      updatedAt: start.addingTimeInterval(-7200))
    var snapshot = BlockedProfiles.getSnapshot(for: profile)
    func current() -> ScheduleSyncRecord.Occurrence? {
      ActiveProfileSyncStore.scheduleRecord(
        profiles: [snapshot], timeZone: .current, at: start.addingTimeInterval(60)
      ).current(at: start.addingTimeInterval(60), after: nil)
    }
    XCTAssertNotNil(current())
    snapshot.createdAt = start
    XCTAssertNotNil(current())
    snapshot.createdAt = start.addingTimeInterval(1)
    XCTAssertNil(current())
    snapshot.createdAt = start.addingTimeInterval(-300)
    snapshot.schedule?.registeredAt = start
    XCTAssertNotNil(current())
    snapshot.schedule?.registeredAt = start.addingTimeInterval(1)
    XCTAssertNil(current())
    snapshot.schedule?.registeredAt = nil
    snapshot.schedule?.updatedAt = start.addingTimeInterval(-900)
    XCTAssertNil(current())
    snapshot.schedule?.updatedAt = start.addingTimeInterval(-901)
    XCTAssertNotNil(current())
    XCTAssertNil(
      snapshot.schedule?.startForWarning(
        at: start.addingTimeInterval(-900), profileCreatedAt: snapshot.createdAt))
  }

  func testConsumedOrderPreventsOlderOccurrenceReturningAfterPhoneEdits() throws {
    let start = date(hour: 9)
    let early = BlockedProfiles(
      name: "A", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    early.createdAt = start.addingTimeInterval(-7200)
    early.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 9, startMinute: 0,
      endHour: 17, endMinute: 0, updatedAt: start.addingTimeInterval(-7200))
    let replacement = BlockedProfiles(
      name: "B", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    replacement.createdAt = early.createdAt
    replacement.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 10, startMinute: 0,
      endHour: 11, endMinute: 0, updatedAt: early.createdAt)
    let a = BlockedProfiles.getSnapshot(for: early)
    var b = BlockedProfiles.getSnapshot(for: replacement)
    let original = ActiveProfileSyncStore.scheduleRecord(
      profiles: [a, b], timeZone: .current, at: start)
    let now = date(hour: 11, minute: 30)
    XCTAssertNil(original.current(at: now, after: nil))
    b.name = "Renamed"
    b.schedule?.updatedAt = now
    b.schedule?.registeredAt = now
    let rename = ActiveProfileSyncStore.scheduleRecord(
      profiles: [a, b], timeZone: .current, previous: original, at: now)
    let deletion = ActiveProfileSyncStore.scheduleRecord(
      profiles: [a], timeZone: .current, previous: original, at: now)
    b.schedule?.startHour = 12
    b.schedule?.endHour = 13
    let timeEdit = ActiveProfileSyncStore.scheduleRecord(
      profiles: [a, b], timeZone: .current, previous: original, at: now)
    XCTAssertEqual(
      timeEdit.current(at: date(hour: 12, minute: 30), after: nil)?.entry.profileId, replacement.id)
    let later = ActiveProfileSyncStore.scheduleRecord(
      profiles: [a, b], timeZone: .current, previous: timeEdit, at: date(hour: 12, minute: 30))
    XCTAssertEqual(later.consumedOrder?.start, date(hour: 12))
    for feed in [rename, deletion, timeEdit] {
      let restored = try JSONDecoder().decode(
        ScheduleSyncRecord.self, from: JSONEncoder().encode(feed))
      XCTAssertEqual(restored.consumedOrder?.profileId, replacement.id)
      XCTAssertNil(restored.current(at: now, after: nil))
      let republished = ActiveProfileSyncStore.scheduleRecord(
        profiles: [a], timeZone: .current, previous: restored, at: now)
      XCTAssertEqual(republished.consumedOrder, restored.consumedOrder)
      XCTAssertNil(republished.current(at: now, after: nil))
    }
  }

  func testZoneChangesPreserveConsumedOrderWithoutBlockingFutureStarts() throws {
    let edmonton = TimeZone(identifier: "America/Edmonton")!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = edmonton
    let now = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2025, month: 1, day: 4, hour: 11, minute: 30)))
    let old = now.addingTimeInterval(-86400 * 10)
    let a = BlockedProfiles(
      name: "A", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    a.createdAt = old
    a.schedule = BlockedProfileSchedule(
      days: [.saturday, .sunday], startHour: 9, startMinute: 0,
      endHour: 17, endMinute: 0, updatedAt: old)
    let b = BlockedProfiles(
      name: "B", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    b.createdAt = old
    b.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 10, startMinute: 0,
      endHour: 11, endMinute: 0, updatedAt: old)
    let aSnapshot = BlockedProfiles.getSnapshot(for: a)
    let bSnapshot = BlockedProfiles.getSnapshot(for: b)
    let original = ActiveProfileSyncStore.scheduleRecord(
      profiles: [aSnapshot, bSnapshot], timeZone: edmonton, at: now)
    for name in ["America/Denver", "America/Vancouver", "America/Winnipeg"] {
      let zone = try XCTUnwrap(TimeZone(identifier: name))
      let updated = ActiveProfileSyncStore.scheduleRecord(
        profiles: [aSnapshot], timeZone: zone, previous: original, at: now)
      let decoded = try JSONDecoder().decode(
        ScheduleSyncRecord.self, from: JSONEncoder().encode(updated))
      XCTAssertEqual(decoded.consumedOrder?.profileId, b.id, name)
      XCTAssertNil(decoded.current(at: now, after: nil), name)
      var local = Calendar(identifier: .gregorian)
      local.timeZone = zone
      let tomorrow = try XCTUnwrap(
        local.date(from: DateComponents(year: 2025, month: 1, day: 5, hour: 9, minute: 30)))
      XCTAssertEqual(decoded.current(at: tomorrow, after: nil)?.entry.profileId, a.id, name)
    }

    // A westward shift can put B's old wall start in the future. New starts after
    // publication remain eligible, and a clock rollback ignores a future marker.
    let west = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
    let changed = ActiveProfileSyncStore.scheduleRecord(
      profiles: [aSnapshot], timeZone: west, previous: original, at: now)
    XCTAssertEqual(changed.consumedOrder?.start, now)
    XCTAssertEqual(
      changed.current(at: now.addingTimeInterval(1800), after: nil)?.entry.profileId, a.id)
    XCTAssertNil(changed.applicableOrder(at: now.addingTimeInterval(-1)))
  }

  func testNewerScheduleVersionIsPreservedAndMalformedCurrentCanRecover() throws {
    let newer = Data("{\"version\":999,\"entries\":\"unreadable\"}".utf8)
    let now = Date(timeIntervalSince1970: 100)
    XCTAssertNil(
      try ActiveProfileSyncStore.scheduleData(
        profiles: [], timeZone: .gmt, previousData: newer, at: now))
    let malformed = Data("{\"version\":1,\"entries\":\"unreadable\"}".utf8)
    let recovered = try XCTUnwrap(
      ActiveProfileSyncStore.scheduleData(
        profiles: [], timeZone: .gmt, previousData: malformed, at: now))
    let decoded = try JSONDecoder().decode(ScheduleSyncRecord.self, from: recovered)
    XCTAssertEqual(decoded.version, ScheduleSyncRecord.currentVersion)
    XCTAssertTrue(decoded.entries.isEmpty)
    XCTAssertNil(
      try ActiveProfileSyncStore.scheduleData(
        profiles: [], timeZone: .gmt, previousData: recovered, at: now))
  }

  func testOnlyScheduledSessionsPublishTheirStart() {
    let profile = BlockedProfiles(
      name: "Scheduled", blockingStrategyId: ManualBlockingStrategy.id, enableMacSync: true)
    profile.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0)
    let start = date(hour: 9)
    let snapshot = SharedData.SessionSnapshot(
      id: "fixture", tag: profile.id.uuidString, blockedProfileId: profile.id, startTime: start,
      forceStarted: false)
    let scheduled = ActiveProfileSyncStore.record(
      session: snapshot, profile: BlockedProfiles.getSnapshot(for: profile), at: start)
    XCTAssertEqual(scheduled.scheduledStartsAt, start)
    var manual = snapshot
    manual.tag = ManualBlockingStrategy.id
    let manualRecord = ActiveProfileSyncStore.record(
      session: manual, profile: BlockedProfiles.getSnapshot(for: profile), at: start)
    XCTAssertNil(manualRecord.scheduledStartsAt)
    XCTAssertNil(manualRecord.scheduledEndsAt)
  }

  func testExplicitResetAdvancesStopMarkerEvenWhenAlreadyInactive() {
    let first = Date(timeIntervalSince1970: 100)
    let idle = ActiveProfileSyncStore.record(session: nil, profile: nil, at: first)
    let reset = ActiveProfileSyncStore.record(
      session: nil, profile: nil, at: first.addingTimeInterval(30), previous: idle,
      explicitStop: true)
    XCTAssertEqual(reset.stoppedAt, first.addingTimeInterval(30))
    let republish = ActiveProfileSyncStore.record(
      session: nil, profile: nil, at: first.addingTimeInterval(60), previous: reset)
    XCTAssertEqual(republish.stoppedAt, reset.stoppedAt)
  }

  private func makeSession(
    startHour: Int, endHour: Int, actualStartHour: Int, minute: Int = 0, day: Int = 14
  ) -> BlockedProfileSession {
    let profile = BlockedProfiles(name: "Scheduled", blockingStrategyId: ManualBlockingStrategy.id)
    profile.schedule = BlockedProfileSchedule(
      days: [.saturday], startHour: startHour, startMinute: 0, endHour: endHour, endMinute: 0)
    let session = BlockedProfileSession(tag: profile.id.uuidString, blockedProfile: profile)
    session.startTime = date(hour: actualStartHour, minute: minute, day: day)
    return session
  }

  private func date(hour: Int, minute: Int = 0, day: Int = 14) -> Date {
    Calendar.current.date(
      from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
  }
}
