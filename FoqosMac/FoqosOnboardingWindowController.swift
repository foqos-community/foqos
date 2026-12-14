import AppKit
import Carbon
import SwiftUI

@MainActor
final class FoqosOnboardingWindowController: NSObject, ObservableObject, NSWindowDelegate {
  private static let completionKey = "hasCompletedMacOnboarding"

  @Published private(set) var isCompleted = UserDefaults.standard.bool(forKey: completionKey)

  private let filterManager: FoqosFilterManager
  private let loginItemController: FoqosLoginItemController
  private var windowController: NSWindowController?

  init(filterManager: FoqosFilterManager, loginItemController: FoqosLoginItemController) {
    self.filterManager = filterManager
    self.loginItemController = loginItemController
  }

  func showIfNeeded() {
    let completed = UserDefaults.standard.bool(forKey: Self.completionKey)
    MacDiagnostics.shared.updateState(
      "onboarding", fields: ["completed": String(completed), "visible": "false"])
    MacDiagnostics.shared.record(
      "onboarding.launch_check", "Checked whether onboarding was completed previously.",
      fields: ["completed": String(completed)]
    )
    guard !UserDefaults.standard.bool(forKey: Self.completionKey) else {
      return
    }

    show()
  }

  func show() {
    MacDiagnostics.shared.record(
      "onboarding.opened", "Showing onboarding.",
      fields: ["status": filterManager.status.diagnosticName])
    MacDiagnostics.shared.updateState(
      "onboarding",
      fields: [
        "completed": String(UserDefaults.standard.bool(forKey: Self.completionKey)),
        "visible": "true",
      ])
    filterManager.refreshStatus()
    loginItemController.refresh()

    if let window = windowController?.window {
      windowController?.showWindow(nil)
      window.makeKeyAndOrderFront(nil)
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
    }

    let onboardingView = MacOnboardingView(
      onComplete: { [weak self] in
        self?.completeOnboarding()
      },
      onDismiss: { [weak self] in
        self?.windowController?.close()
      }
    )
    .environmentObject(filterManager)
    .environmentObject(loginItemController)
    .environmentObject(self)

    let hostingController = NSHostingController(rootView: onboardingView)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
      styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Welcome to Foqos"
    window.delegate = self
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.backgroundColor = .clear
    window.contentMinSize = NSSize(width: 480, height: 640)
    window.contentViewController = hostingController
    window.setContentSize(NSSize(width: 520, height: 680))
    window.center()
    window.standardWindowButton(.zoomButton)?.isHidden = true

    let windowController = NSWindowController(window: window)
    self.windowController = windowController
    windowController.showWindow(nil)
    window.makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
  }

  private func completeOnboarding() {
    // Only the first completion turns on Open at Login, so reopening setup keeps an opt-out.
    if !isCompleted {
      loginItemController.completeFirstSetup()
    }
    MacDiagnostics.shared.record(
      "onboarding.completed", "User completed onboarding with the filter enabled.")
    UserDefaults.standard.set(true, forKey: Self.completionKey)
    isCompleted = true
    windowController?.close()
  }

  func windowWillClose(_ notification: Notification) {
    let completed = UserDefaults.standard.bool(forKey: Self.completionKey)
    MacDiagnostics.shared.record(
      "onboarding.closed", "Onboarding window closed.",
      fields: ["completed": String(completed), "status": filterManager.status.diagnosticName]
    )
    MacDiagnostics.shared.updateState(
      "onboarding", fields: ["completed": String(completed), "visible": "false"])
  }
}

@MainActor
final class FoqosMacAppDelegate: NSObject, NSApplicationDelegate {
  private var filterManager: FoqosFilterManager?
  private var controller: FoqosMacController?
  private enum PendingQuit {
    case ordinary
    case system
  }
  private var pendingQuit: PendingQuit?
  private var loginItemController: FoqosLoginItemController?
  private var onboardingController: FoqosOnboardingWindowController?
  private var hasFinishedLaunching = false

  func configure(
    filterManager: FoqosFilterManager,
    controller: FoqosMacController,
    loginItemController: FoqosLoginItemController,
    onboardingController: FoqosOnboardingWindowController
  ) {
    self.filterManager = filterManager
    self.controller = controller
    self.loginItemController = loginItemController
    self.onboardingController = onboardingController

    if hasFinishedLaunching {
      onboardingController.showIfNeeded()
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    hasFinishedLaunching = true
    onboardingController?.showIfNeeded()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    filterManager?.refreshStatus()
    loginItemController?.refresh()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let isSystemQuit = MacQuitPolicy.isSystemQuit(NSAppleEventManager.shared().currentAppleEvent)
    if pendingQuit != nil {
      if isSystemQuit { pendingQuit = .system }
      return .terminateLater
    }
    guard let controller, let filterManager else {
      return isSystemQuit ? .terminateNow : .terminateCancel
    }
    if !isSystemQuit && controller.isLocked {
      MacDiagnostics.shared.record("app.quit_refused", "An iPhone session prevents quitting.")
      return .terminateCancel
    }
    pendingQuit = isSystemQuit ? .system : .ordinary
    let pending = filterManager.prepareToQuit(isSystemQuit: isSystemQuit) {
      [weak self, weak controller] success in
      guard let self else { return }
      let allowed = MacQuitPolicy.allowsQuit(
        isSystemQuit: self.pendingQuit == .system, saveSucceeded: success,
        isLocked: controller?.isLocked != false)
      self.pendingQuit = nil
      if !allowed {
        MacDiagnostics.shared.record(
          "app.quit_refused", "Rules did not settle or an iPhone session started.", level: .warning)
      }
      sender.reply(toApplicationShouldTerminate: allowed)
    }
    if pending { return .terminateLater }
    pendingQuit = nil
    return .terminateNow
  }

  func applicationWillTerminate(_ notification: Notification) {
    MacDiagnostics.shared.record("app.terminating", "Foqos Mac is terminating.")
    MacDiagnostics.shared.flush()
  }
}
