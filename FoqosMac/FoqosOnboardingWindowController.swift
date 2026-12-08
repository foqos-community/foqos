import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class FoqosOnboardingWindowController: NSObject, ObservableObject, NSWindowDelegate {
  private static let completionKey = "hasCompletedMacOnboarding"

  var isCompleted: Bool { UserDefaults.standard.bool(forKey: Self.completionKey) }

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
      onSkip: { [weak self] in
        self?.completeOnboarding(skip: true)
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

  private func completeOnboarding(skip: Bool = false) {
    if let warning = loginItemController.completeFirstSetup(isCompleted: isCompleted, skip: skip) {
      let alert = NSAlert()
      alert.messageText =
        warning == .cancellation
        ? "Open at Login Could Not Be Turned Off" : "Open at Login Is Not Enabled"
      switch warning {
      case .approval:
        alert.informativeText =
          "Approve Foqos in Login Items so it can open after a restart. You can continue setup now."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Open Login Items Settings")
      case .cancellation:
        alert.informativeText =
          "Foqos may still open at login. Turn it off in Login Items Settings or try again from the Foqos menu."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Open Login Items Settings")
      case .failure(let message):
        alert.informativeText =
          "Open at Login could not be enabled: \(message)\n\nYou can change it from the Foqos menu."
        alert.addButton(withTitle: "Continue")
      case .unavailable:
        alert.informativeText =
          "Foqos may miss iPhone updates after a restart. You can change Open at Login from the Foqos menu."
        alert.addButton(withTitle: "Continue")
      }
      if alert.runModal() == .alertSecondButtonReturn {
        SMAppService.openSystemSettingsLoginItems()
      }
    }
    MacDiagnostics.shared.record(
      "onboarding.completed", "User completed onboarding with the filter enabled.")
    UserDefaults.standard.set(true, forKey: Self.completionKey)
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
  private var loginItemController: FoqosLoginItemController?
  private var onboardingController: FoqosOnboardingWindowController?
  private var hasFinishedLaunching = false

  func configure(
    filterManager: FoqosFilterManager,
    loginItemController: FoqosLoginItemController,
    onboardingController: FoqosOnboardingWindowController
  ) {
    self.filterManager = filterManager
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

  func applicationWillTerminate(_ notification: Notification) {
    MacDiagnostics.shared.record("app.terminating", "Foqos Mac is terminating.")
    MacDiagnostics.shared.flush()
  }
}
