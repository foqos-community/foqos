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
