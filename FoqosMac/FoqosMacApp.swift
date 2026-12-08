import Darwin
import SwiftUI

@main
struct FoqosMacApp: App {
  @NSApplicationDelegateAdaptor(FoqosMacAppDelegate.self) private var appDelegate

  @StateObject private var appSettings: MacAppSettingsModel
  @StateObject private var controller: FoqosMacController
  @StateObject private var filterManager: FoqosFilterManager
  @StateObject private var loginItemController: FoqosLoginItemController
  @StateObject private var onboardingController: FoqosOnboardingWindowController
  @StateObject private var updaterController: FoqosUpdaterController

  init() {
    let appFields = [
      "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
      "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
      "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
    ]
    MacDiagnostics.shared.record(
      "app.launched", "Foqos Mac launched; local diagnostics are active.", fields: appFields)
    MacDiagnostics.shared.updateState("app", fields: appFields)
    let appSettings = MacAppSettingsModel()
    _appSettings = StateObject(wrappedValue: appSettings)
    let filterManager = FoqosFilterManager()
    let loginItemController = FoqosLoginItemController()
    let onboardingController = FoqosOnboardingWindowController(
      filterManager: filterManager, loginItemController: loginItemController)
    let controller = FoqosMacController(filterManager: filterManager, appSettings: appSettings)
    _filterManager = StateObject(wrappedValue: filterManager)
    _loginItemController = StateObject(wrappedValue: loginItemController)
    _controller = StateObject(wrappedValue: controller)
    _onboardingController = StateObject(wrappedValue: onboardingController)
    _updaterController = StateObject(wrappedValue: FoqosUpdaterController())
    appDelegate.configure(
      filterManager: filterManager,
      controller: controller,
      loginItemController: loginItemController,
      onboardingController: onboardingController
    )

    #if DEBUG
      if CommandLine.arguments.contains("--reset-network-extension") {
        Task { @MainActor in
          filterManager.resetForDevelopment { result in
            switch result {
            case .success(let requiresRestart):
              if requiresRestart {
                print("Foqos reset is pending. Restart this Mac to finish removing the extension.")
              } else {
                print(
                  "Foqos filter configuration was removed and the system extension was deactivated."
                )
              }
              exit(EXIT_SUCCESS)
            case .failure(let error):
              fputs("Unable to reset Foqos: \(error.localizedDescription)\n", stderr)
              exit(EXIT_FAILURE)
            }
          }
        }
      }
    #endif
  }

  var body: some Scene {
    MenuBarExtra {
      MenuBarContentView()
        .environmentObject(controller)
        .environmentObject(appSettings)
        .environmentObject(filterManager)
        .environmentObject(loginItemController)
        .environmentObject(onboardingController)
        .environmentObject(updaterController)
    } label: {
      Label("Foqos", systemImage: menuBarSystemImage)
    }
    .menuBarExtraStyle(.window)
  }

  private var menuBarSystemImage: String {
    if appSettings.isEnforcing { return "hourglass.circle.fill" }
    switch filterManager.status {
    case .approvalRequired, .disabled, .failed, .notConfigured, .requiresRestart:
      return "exclamationmark.triangle.fill"
    case .enabled:
      return controller.isBlocking || appSettings.isEnforcing
        ? "hourglass.circle.fill" : "hourglass"
    case .activatingExtension, .configuringFilter, .unknown:
      return "hourglass"
    }
  }
}
