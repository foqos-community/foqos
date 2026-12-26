import XCTest

@testable import foqos

final class ActiveProfileDeadlineTests: XCTestCase {
  func testSnapshotDeadlinesMatchPhoneCalculation() {
    let start = Date(timeIntervalSince1970: 1_000)
    let profile = BlockedProfiles(
      name: "Fixture", blockingStrategyId: QRTimerBlockingStrategy.id,
      strategyData: StrategyTimerData.toData(
        from: StrategyTimerData(durationInMinutes: 30, hideStopButton: false)),
      enableBreaks: true, breakTimeInMinutes: 15, allowMultipleBreaks: true, enableMacSync: true)
    let session = BlockedProfileSession(tag: QRTimerBlockingStrategy.id, blockedProfile: profile)
    session.startTime = start
    session.breakStartTime = start.addingTimeInterval(60)
    session.usedBreakDurationInSeconds = 180
    var snapshot = SharedData.SessionSnapshot(
      id: "fixture", tag: session.tag, blockedProfileId: profile.id, startTime: start,
      breakStartTime: session.breakStartTime, usedBreakDurationInSeconds: 180, forceStarted: false)
    let profileSnapshot = BlockedProfiles.getSnapshot(for: profile)
    var record = ActiveProfileSyncStore.record(
      session: snapshot, profile: profileSnapshot, at: start)
    XCTAssertEqual(record.blockingStrategyId, QRTimerBlockingStrategy.id)
    XCTAssertEqual(record.endsAt, SessionTimeCalculator.expectedSessionEndTime(for: session))
    XCTAssertEqual(record.breakEndsAt, SessionTimeCalculator.breakOrPauseEndTime(for: session))

    snapshot.pauseStartTime = start
    session.pauseStartTime = start
    record = ActiveProfileSyncStore.record(session: snapshot, profile: profileSnapshot, at: start)
    XCTAssertEqual(record.pauseEndsAt, SessionTimeCalculator.breakOrPauseEndTime(for: session))
    XCTAssertNil(record.breakEndsAt)
    snapshot.endTime = start
    record = ActiveProfileSyncStore.record(session: snapshot, profile: profileSnapshot, at: start)
    XCTAssertEqual(record.state, .inactive)
    XCTAssertNil(record.blockingStrategyId)
    XCTAssertNil(record.endsAt)
    XCTAssertNil(record.pauseEndsAt)
  }
}
