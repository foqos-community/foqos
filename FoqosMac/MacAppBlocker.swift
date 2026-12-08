import AppKit
import Foundation

// Inspired by Zone's AppBlocker. See Zone-MIT-LICENSE.txt for its full license.
@MainActor
protocol MacRunningApplication: AnyObject {
  var bundleIdentifier: String? { get }
  var processIdentifier: pid_t { get }
  var launchDate: Date? { get }
  var isTerminated: Bool { get }
  var activationPolicy: NSApplication.ActivationPolicy { get }
  var applicationURL: URL? { get }
  func terminate() -> Bool
  func forceTerminate() -> Bool
}

extension NSRunningApplication: MacRunningApplication {
  var applicationURL: URL? { bundleURL }
}

@MainActor
final class MacAppBlocker {
  static func activeProfileID(for record: ActiveProfileSyncRecord?, at date: Date) -> UUID? {
    guard MacBlockingPolicy.effectiveState(for: record, at: date) == .active else { return nil }
    return record?.profileId
  }

  private struct ProcessIdentity: Hashable {
    let pid: pid_t
    let launchDate: Date?
  }

  private struct PendingQuit {
    let app: any MacRunningApplication
    let task: Task<Void, Never>
  }

  typealias Sleep = () async throws -> Void
  private let runningApplications: () -> [any MacRunningApplication]
  private let sleep: Sleep
  private let processID: pid_t
  private let onFailure: () -> Void
  private let isCurrent: () -> Bool
  private var observerTokens: [NSObjectProtocol] = []
  private let center: NotificationCenter?
  private var profileID: UUID?
  private var sessionID: String?
  private var bundleIDs: Set<String> = []
  private var pending: [ProcessIdentity: PendingQuit] = [:]

  init(
    runningApplications: @escaping () -> [any MacRunningApplication],
    center: NotificationCenter? = nil,
    processID: pid_t = ProcessInfo.processInfo.processIdentifier,
    sleep: @escaping Sleep = { try await Task.sleep(for: .milliseconds(800)) },
    onFailure: @escaping () -> Void = {},
    isCurrent: @escaping () -> Bool = { true }
  ) {
    self.runningApplications = runningApplications
    self.center = center
    self.processID = processID
    self.sleep = sleep
    self.onFailure = onFailure
    self.isCurrent = isCurrent
    if let center {
      for name in [
        NSWorkspace.didLaunchApplicationNotification,
        NSWorkspace.didActivateApplicationNotification,
      ] {
        observerTokens.append(
          center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            guard
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication
            else { return }
            Task { @MainActor in self?.consider(app) }
          })
      }
    }
  }

  deinit {
    for token in observerTokens { center?.removeObserver(token) }
    for quit in pending.values { quit.task.cancel() }
  }

  func update(profileID: UUID?, sessionID: String?, bundleIDs: Set<String>) {
    if self.profileID != profileID || self.sessionID != sessionID || self.bundleIDs != bundleIDs {
      for quit in pending.values { quit.task.cancel() }
      pending.removeAll()
      self.profileID = profileID
      self.sessionID = sessionID
      self.bundleIDs = bundleIDs
    }
    guard profileID != nil else { return }
    for app in runningApplications() { consider(app) }
  }

  func consider(_ app: any MacRunningApplication) {
    guard eligible(app) else { return }
    let key = ProcessIdentity(pid: app.processIdentifier, launchDate: app.launchDate)
    for (identity, quit) in pending.filter({ $0.key.pid == key.pid }) {
      if quit.app.isTerminated {
        quit.task.cancel()
        pending[identity] = nil
      } else if identity.launchDate == key.launchDate || identity.launchDate == nil
        || key.launchDate == nil
      {
        return
      }
    }
    let requested = app.terminate()
    let task = Task { @MainActor [weak self, app] in
      guard let self else { return }
      do { try await self.sleep() } catch { return }
      guard !Task.isCancelled else { return }
      guard self.eligible(app) else {
        self.pending[key] = nil
        return
      }
      let accepted = app.forceTerminate()
      if accepted && !app.isTerminated {
        do { try await self.sleep() } catch { return }
        guard !Task.isCancelled else { return }
      }
      self.pending[key] = nil
      if self.eligible(app) { self.onFailure() }
    }
    pending[key] = PendingQuit(app: app, task: task)
    if !requested && app.isTerminated {
      pending[key]?.task.cancel()
      pending[key] = nil
    }
  }

  private func eligible(_ app: any MacRunningApplication) -> Bool {
    guard isCurrent(), profileID != nil, let id = app.bundleIdentifier, bundleIDs.contains(id),
      !MacAppSettingsModel.isProtected(id), app.processIdentifier != processID,
      app.activationPolicy == .regular || app.activationPolicy == .accessory, !app.isTerminated
    else { return false }
    guard let url = app.applicationURL?.resolvingSymlinksInPath().standardizedFileURL else {
      return false
    }
    return !MacAppSettingsModel.isSystemService(url)
  }
}
