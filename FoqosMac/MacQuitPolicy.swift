import Carbon

enum MacQuitPolicy {
  static func isLocked(_ state: ActiveProfileSyncRecord.State?) -> Bool {
    state != nil && state != .inactive
  }

  static func isSystemQuit(eventID: AEEventID?, reason: OSType?) -> Bool {
    eventID == AEEventID(kAEQuitApplication)
      && [
        kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart,
        kAEShutDown,
      ].contains(where: { OSType($0) == reason })
  }
}
