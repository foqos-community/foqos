import Carbon
import XCTest

final class MacQuitPolicyTests: XCTestCase {
  func testSessionStatesLockQuit() {
    XCTAssertFalse(MacQuitPolicy.isLocked(nil))
    XCTAssertFalse(MacQuitPolicy.isLocked(.inactive))
    XCTAssertTrue(MacQuitPolicy.isLocked(.active))
    XCTAssertTrue(MacQuitPolicy.isLocked(.paused))
    XCTAssertTrue(MacQuitPolicy.isLocked(.breakActive))
  }

  func testSystemQuitReasonsRequireQuitEvent() {
    for reason in [
      kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart,
      kAEShutDown,
    ] {
      XCTAssertTrue(
        MacQuitPolicy.isSystemQuit(eventID: AEEventID(kAEQuitApplication), reason: OSType(reason)))
      XCTAssertFalse(MacQuitPolicy.isSystemQuit(eventID: nil, reason: OSType(reason)))
    }
    XCTAssertFalse(MacQuitPolicy.isSystemQuit(eventID: AEEventID(kAEQuitApplication), reason: nil))
    XCTAssertFalse(
      MacQuitPolicy.isSystemQuit(eventID: AEEventID(kAEQuitApplication), reason: OSType(kAEQuitAll))
    )
  }
}
