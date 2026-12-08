import AppKit
import Foundation

@MainActor
final class FoqosMacController: ObservableObject {
  @Published private(set) var syncedRecord: ActiveProfileSyncRecord?
  private var schedules: ScheduleSyncRecord?

  private func resolution(at date: Date = Date()) -> MacBlockingPolicy.Resolution {
    MacBlockingPolicy.resolve(record: syncedRecord, schedules: schedules, at: date)
  }

  var effectiveRecord: ActiveProfileSyncRecord? { resolution().record }
  var isMacScheduleActive: Bool { resolution().isMacScheduleActive }

  private let cloudStore = NSUbiquitousKeyValueStore.default
  private let filterManager: FoqosFilterManager
  private var cloudObserver: NSObjectProtocol?
  private var identityObserver: NSObjectProtocol?
  private var wakeObserver: NSObjectProtocol?
  private var clockObserver: NSObjectProtocol?
  private var transitionTimer: Timer?
  private let diagnostics = MacDiagnostics.shared

  private var blockingDecision: MacBlockingPolicy.Decision {
    MacBlockingPolicy.decision(for: effectiveRecord)
  }

  var isLocked: Bool {
    MacQuitPolicy.isLocked(syncedRecord?.state)
  }

  var isBlocking: Bool { blockingDecision.rules.isEnabled }

  var activeDomains: [String] { isBlocking ? blockingDecision.rules.domains : [] }

  var effectiveState: ActiveProfileSyncRecord.State? {
    MacBlockingPolicy.effectiveState(for: effectiveRecord)
  }

  var isAllowModeActive: Bool { blockingDecision.reason == .allowModeUnsupportedOnMac }

  var isICloudAvailable: Bool {
    FileManager.default.ubiquityIdentityToken != nil
  }

  init(filterManager: FoqosFilterManager = FoqosFilterManager()) {
    self.filterManager = filterManager

    startObserving()
    refreshFromCloud(trigger: "app_launch")
  }

  deinit {
    transitionTimer?.invalidate()
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    if let clockObserver { NotificationCenter.default.removeObserver(clockObserver) }
    if let cloudObserver {
      NotificationCenter.default.removeObserver(cloudObserver)
    }
    if let identityObserver {
      NotificationCenter.default.removeObserver(identityObserver)
    }
  }

  func refreshFromCloud(trigger: String = "manual_refresh") {
    let attemptID = UUID().uuidString
    let accepted = cloudStore.synchronize()
    let fields = [
      "attemptID": attemptID, "trigger": trigger,
      "iCloudIdentityAvailable": String(isICloudAvailable),
      "synchronizeAccepted": String(accepted),
    ]
    diagnostics.record(
      "sync.refresh_requested",
      "Reading the local iCloud cache; synchronize acceptance does not confirm server delivery.",
      level: accepted && isICloudAvailable ? .info : .warning, fields: fields
    )

    if let scheduleData = cloudStore.data(forKey: ScheduleSyncRecord.storeKey) {
      do {
        let decoded = try JSONDecoder().decode(ScheduleSyncRecord.self, from: scheduleData)
        if TimeZone(identifier: decoded.timeZoneIdentifier) == nil {
          schedules = nil
          diagnostics.record(
            "schedule.decode_failed", "Schedule time zone is unknown.", level: .error)
        } else {
          schedules = decoded
        }
        if decoded.invalidEntryCount > 0 {
          diagnostics.record(
            "schedule.invalid_entries", "Invalid schedule entries were dropped.",
            level: .warning, fields: ["count": String(decoded.invalidEntryCount)])
        }
      } catch {
        schedules = nil
        diagnostics.record(
          "schedule.decode_failed", "The schedule record could not be decoded.", level: .error)
      }
    } else {
      schedules = nil
    }
    refreshPhoneRecord(fields: fields, attemptID: attemptID)
  }

  private func refreshPhoneRecord(fields: [String: String], attemptID: String) {
    guard let data = cloudStore.data(forKey: ActiveProfileSyncRecord.storeKey) else {
      syncedRecord = nil
      diagnostics.record(
        "sync.record_missing",
        "No profile record is available in the local iCloud cache. Waiting for an iPhone update.",
        level: .warning, fields: fields
      )
      diagnostics.updateState(
        "sync", fields: fields.merging(["result": "record_missing"]) { _, new in new })
      applyCurrentRules(attemptID: attemptID)
      return
    }

    do {
      let record = try JSONDecoder().decode(ActiveProfileSyncRecord.self, from: data)
      let changed = record != syncedRecord
      syncedRecord = record
      let details = fields.merging(ProfileSyncDiagnostics.fields(for: record)) { _, new in new }
        .merging([
          "changed": String(changed), "payloadBytes": String(data.count), "result": "decoded",
        ]) { _, new in new }
      diagnostics.record(
        "sync.record_decoded", "Read a profile record from the local iCloud cache.", fields: details
      )
      diagnostics.updateState("sync", fields: details)
    } catch {
      syncedRecord = nil
      let details = fields.merging(ProfileSyncDiagnostics.fields(for: error)) { _, new in new }
        .merging(["payloadBytes": String(data.count), "result": "decode_failed"]) { _, new in new }
      diagnostics.record(
        "sync.decode_failed",
        "The cached profile could not be decoded. Evaluating available schedules.",
        level: .error, fields: details
      )
      diagnostics.updateState("sync", fields: details)
    }
    applyCurrentRules(attemptID: attemptID)
  }

  func quit() {
    NSApplication.shared.terminate(nil)
  }

  private func startObserving() {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.applyCurrentRules(attemptID: UUID().uuidString) }
    }
    clockObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name.NSSystemClockDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.applyCurrentRules(attemptID: UUID().uuidString) }
    }
    cloudObserver = NotificationCenter.default.addObserver(
      forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
      object: cloudStore,
      queue: .main
    ) { [weak self] notification in
      let reason = ProfileSyncDiagnostics.changeReason(
        notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
      )
      let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
      Task { @MainActor in
        self?.diagnostics.record(
          "sync.external_change", "iCloud reported a change to the Mac key-value store.",
          level: reason == "quota_violation" ? .error : .info,
          fields: [
            "reason": reason, "changedKeyCount": String(keys.count),
            "includesProfileKey": String(keys.contains(ActiveProfileSyncRecord.storeKey)),
          ]
        )
        self?.refreshFromCloud(trigger: reason)
      }
    }
    identityObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name.NSUbiquityIdentityDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.diagnostics.record(
          "sync.identity_changed",
          "The Mac's iCloud identity changed. Rechecking the profile cache.")
        self?.refreshFromCloud(trigger: "identity_changed")
      }
    }
  }

  private func applyCurrentRules(attemptID: String) {
    transitionTimer?.invalidate()
    transitionTimer = nil
    let now = Date()
    let resolved = resolution(at: now)
    let decision = MacBlockingPolicy.decision(for: resolved.record, at: now)
    if let deadline = resolved.nextTransition {
      let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
        Task { @MainActor in self?.applyCurrentRules(attemptID: UUID().uuidString) }
      }
      transitionTimer = timer
      RunLoop.main.add(timer, forMode: .common)
    }
    diagnostics.record(
      "schedule.decision", "Resolved phone and schedule state.",
      fields: [
        "source": resolved.isMacScheduleActive ? "mac_schedule" : "phone",
        "profileID": resolved.record?.profileId?.uuidString ?? "none",
        "start": resolved.isMacScheduleActive
          ? String(resolved.record!.updatedAt.timeIntervalSince1970) : "none",
        "end": resolved.record?.scheduledEndsAt.map { String($0.timeIntervalSince1970) } ?? "none",
      ])
    objectWillChange.send()
    let fields = [
      "attemptID": attemptID, "reason": decision.reason.rawValue,
      "blockingRequested": String(decision.rules.isEnabled),
      "domainCount": String(decision.rules.domains.count),
    ]
    diagnostics.record(
      "sync.rules_selected",
      "Selected website rules from the cached profile; submitting them to the filter manager.",
      level: decision.reason == .allowModeUnsupportedOnMac ? .warning : .info, fields: fields
    )
    diagnostics.updateState("rules", fields: fields)
    filterManager.setRules(decision.rules, attemptID: attemptID)
  }
}
