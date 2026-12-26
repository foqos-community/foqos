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
      let event = makeEvent()
      event.setAttribute(
        NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(kAEQuitReason))
      XCTAssertTrue(MacQuitPolicy.isSystemQuit(event))
    }
    XCTAssertFalse(MacQuitPolicy.isSystemQuit(nil))
    let event = makeEvent()
    XCTAssertFalse(MacQuitPolicy.isSystemQuit(event))
    event.setAttribute(
      NSAppleEventDescriptor(enumCode: OSType(kAEQuitAll)), forKeyword: AEKeyword(kAEQuitReason))
    XCTAssertFalse(MacQuitPolicy.isSystemQuit(event))
    let parameterEvent = makeEvent()
    parameterEvent.setParam(
      NSAppleEventDescriptor(enumCode: OSType(kAERestart)), forKeyword: AEKeyword(kAEQuitReason))
    XCTAssertTrue(MacQuitPolicy.isSystemQuit(parameterEvent))
  }

  private func makeEvent() -> NSAppleEventDescriptor {
    NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
  }
}
