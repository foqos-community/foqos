import AppKit
import Foundation

// Inspired by Zone's AppBlocker. See Zone-MIT-LICENSE.txt for its full license.
@MainActor
protocol MacRunningApplication: AnyObject {
  var bundleIdentifier: String? { get }
  var isTerminated: Bool { get }
  var applicationURL: URL? { get }
  func isSameApplication(as other: any MacRunningApplication) -> Bool
  func isUserFacingApplication(at url: URL) -> Bool
  func terminate() -> Bool
  func forceTerminate() -> Bool
}

extension NSRunningApplication: MacRunningApplication {
  var applicationURL: URL? { bundleURL }
  func isUserFacingApplication(at url: URL) -> Bool {
    guard let bundle = MacAppSettingsModel.selectableBundle(at: url) else { return false }
    return bundle.bundleIdentifier?.lowercased() == bundleIdentifier?.lowercased()
  }
  func isSameApplication(as other: any MacRunningApplication) -> Bool {
    guard let other = other as? NSRunningApplication else { return false }
    return isEqual(other)
  }
}

@MainActor
final class MacAppBlocker {
  private struct PendingQuit {
    let id: UUID
    let app: any MacRunningApplication
    let task: Task<Void, Never>
  }

  typealias Sleep = () async throws -> Void
  private let runningApplications: () -> [any MacRunningApplication]
  private let sleep: Sleep
  private let currentApplication: (any MacRunningApplication)?
  private var stopObserving: (() -> Void)?
  private let onFailure: () -> Void
  private let onFailuresChanged: (Bool) -> Void
  private let isCurrent: () -> Bool
  private var observerTokens: [NSObjectProtocol] = []
  private let center: NotificationCenter?
  private var profileID: UUID?
  private var sessionID: String?
  private var bundleIDs: Set<String> = []
  private var pending: [PendingQuit] = []
  private var failedApps: [any MacRunningApplication] = []

  init(
    runningApplications: @escaping () -> [any MacRunningApplication],
    center: NotificationCenter? = nil,
    currentApplication: (any MacRunningApplication)? = nil,
    observeChanges: ((@escaping () -> Void) -> () -> Void)? = nil,
    sleep: @escaping Sleep = { try await Task.sleep(for: .milliseconds(800)) },
    onFailure: @escaping () -> Void = {},
    onFailuresChanged: @escaping (Bool) -> Void = { _ in },
    isCurrent: @escaping () -> Bool = { true }
  ) {
    self.runningApplications = runningApplications
    self.center = center
    self.currentApplication = currentApplication
    self.sleep = sleep
    self.onFailure = onFailure
    self.onFailuresChanged = onFailuresChanged
    self.isCurrent = isCurrent
    stopObserving = observeChanges? { [weak self] in
      Task { @MainActor in self?.scanRunningApplications() }
    }
    if let center {
      observerTokens.append(
        center.addObserver(
          forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
          guard
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
              as? NSRunningApplication
          else { return }
          Task { @MainActor in self?.consider(app) }
        })
    }
  }

  deinit {
    for token in observerTokens { center?.removeObserver(token) }
    stopObserving?()
    for quit in pending { quit.task.cancel() }
  }

  func update(profileID: UUID?, sessionID: String?, bundleIDs: Set<String>) {
    if self.profileID != profileID || self.sessionID != sessionID {
      clearFailures()
    }
    if self.profileID != profileID || self.sessionID != sessionID || self.bundleIDs != bundleIDs {
      for quit in pending { quit.task.cancel() }
      pending.removeAll()
      self.profileID = profileID
      self.sessionID = sessionID
      self.bundleIDs = bundleIDs
    }
    scanRunningApplications()
  }

  private func scanRunningApplications() {
    guard profileID != nil else { return }
    let apps = runningApplications()
    let previouslyFailed = !failedApps.isEmpty
    failedApps.removeAll { failed in
      !eligible(failed) || !apps.contains { $0.isSameApplication(as: failed) }
    }
    if previouslyFailed && failedApps.isEmpty { onFailuresChanged(false) }
    for app in apps { consider(app) }
  }

  private func clearFailures() {
    guard !failedApps.isEmpty else { return }
    failedApps.removeAll()
    onFailuresChanged(false)
  }

  func consider(_ app: any MacRunningApplication) {
    guard eligible(app) else { return }
    for quit in pending where quit.app.isTerminated { quit.task.cancel() }
    pending.removeAll { $0.app.isTerminated }
    guard !pending.contains(where: { $0.app.isSameApplication(as: app) }) else { return }
    let id = UUID()
    let requested = app.terminate()
    let sleep = self.sleep
    let task = Task { @MainActor [weak self, app] in
      do { try await sleep() } catch { return }
      guard !Task.isCancelled else { return }
      guard self?.eligible(app) == true else {
        self?.pending.removeAll { $0.id == id }
        return
      }
      let accepted = app.forceTerminate()
      if accepted && !app.isTerminated {
        do { try await sleep() } catch { return }
        guard !Task.isCancelled else { return }
      }
      self?.pending.removeAll { $0.id == id }
      if let self, self.eligible(app) {
        if !self.failedApps.contains(where: { $0.isSameApplication(as: app) }) {
          let wasEmpty = self.failedApps.isEmpty
          self.failedApps.append(app)
          if wasEmpty { self.onFailuresChanged(true) }
        }
        self.onFailure()
      }
    }
    pending.append(PendingQuit(id: id, app: app, task: task))
    if !requested && app.isTerminated {
      task.cancel()
      pending.removeAll { $0.id == id }
    }
  }

  private func eligible(_ app: any MacRunningApplication) -> Bool {
    guard isCurrent(), profileID != nil, let id = app.bundleIdentifier,
      bundleIDs.contains(where: { $0.lowercased() == id.lowercased() }),
      !MacAppSettingsModel.isProtected(id),
      !(currentApplication.map { app.isSameApplication(as: $0) } ?? false), !app.isTerminated
    else { return false }
    guard let url = app.applicationURL?.resolvingSymlinksInPath().standardizedFileURL else {
      return false
    }
    return !MacAppSettingsModel.isSystemService(url) && app.isUserFacingApplication(at: url)
  }
}
