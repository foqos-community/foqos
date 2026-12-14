import Carbon
import Foundation

enum MacQuitPolicy {
  static func allowsQuit(isSystemQuit: Bool, saveSucceeded: Bool, isLocked: Bool) -> Bool {
    isSystemQuit || (saveSucceeded && !isLocked)
  }

  static func isLocked(_ state: ActiveProfileSyncRecord.State?) -> Bool {
    state != nil && state != .inactive
  }

  static func isSystemQuit(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == AEEventClass(kCoreEventClass),
      event.eventID == AEEventID(kAEQuitApplication)
    else { return false }
    // AERegistry.h also describes the quit reason as a parameter.
    let reason =
      (event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
      ?? event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)))?.enumCodeValue
    return [
      kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart,
      kAEShutDown,
    ].contains(where: { OSType($0) == reason })
  }
}
