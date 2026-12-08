import ServiceManagement
import SwiftUI

struct MenuBarContentView: View {
  @EnvironmentObject private var controller: FoqosMacController
  @EnvironmentObject private var filterManager: FoqosFilterManager
  @EnvironmentObject private var loginItemController: FoqosLoginItemController
  @EnvironmentObject private var onboardingController: FoqosOnboardingWindowController
  @EnvironmentObject private var updaterController: FoqosUpdaterController
  @State private var loginError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      statusHeader

      Divider()

      blockedDomainsSection

      Divider()

      footer

      actions
    }
    .padding(.horizontal, 16)
    .padding(.top, 16)
    .padding(.bottom, 8)
    .frame(width: 360)
    .alert(
      "Open at Login Could Not Be Changed",
      isPresented: Binding(
        get: { loginError != nil }, set: { if !$0 { loginError = nil } }
      )
    ) {
      Button("OK") { loginError = nil }
    } message: {
      Text(loginError ?? "")
    }
    .onAppear {
      filterManager.refreshStatus()
      loginItemController.refresh()
    }
  }

  private var statusHeader: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: controller.isBlocking ? "hourglass.circle.fill" : "hourglass.circle")
        .font(.title)
        .foregroundStyle(controller.isBlocking ? .blue : .secondary)

      VStack(alignment: .leading, spacing: 3) {
        Text(statusTitle)
          .font(.headline)

        Text(statusDetail)
          .font(.caption)
          .foregroundStyle(.secondary)

        if !controller.isICloudAvailable {
          Text("Sign in to iCloud to receive iPhone updates.")
            .font(.caption)
            .foregroundStyle(.orange)
        }

        if let loginItemWarning {
          Text(loginItemWarning)
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }

        if loginItemController.status == .requiresApproval {
          Button("Open Login Items Settings") {
            SMAppService.openSystemSettingsLoginItems()
          }
          .buttonStyle(.link)
          .font(.caption)

          Button("Cancel Open at Login Request") {
            setLoginEnabled(false)
          }
          .buttonStyle(.link)
          .font(.caption)
        }
      }

      Spacer()
    }
  }

  private var blockedDomainsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Blocked Websites")
        .font(.subheadline.weight(.semibold))

      if controller.activeDomains.isEmpty {
        Text(emptyDomainMessage)
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(controller.activeDomains, id: \.self) { domain in
          Label(domain, systemImage: "globe")
            .lineLimit(1)
        }
      }
    }
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: filterStatusSymbol)
          .foregroundStyle(filterStatusColor)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 2) {
          Text(filterStatusTitle)
            .font(.caption.weight(.semibold))

          if filterManager.status != .enabled {
            Text(filterManager.statusText)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        Spacer(minLength: 8)

        if showsSetupButton {
          Button(setupButtonTitle) {
            onboardingController.show()
          }
        }
      }
    }
  }

  private var actions: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Open at Login")
          .font(.callout)
          .accessibilityHidden(true)

        Spacer()

        Toggle(
          "Open at Login",
          isOn: Binding(
            get: { loginItemController.status == .enabled },
            set: { enabled in
              setLoginEnabled(enabled)
              if enabled && loginItemController.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
              }
            }
          )
        )
        .toggleStyle(.switch)
        .controlSize(.mini)
        .labelsHidden()
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .help("Open Foqos when you log in so it keeps receiving iPhone updates")

      MenuActionItem(
        title: "Check for Updates",
        isEnabled: updaterController.isConfigured
      ) {
        updaterController.checkForUpdates()
      }
      .help(updaterHelpText)

      MenuActionItem(title: "Refresh State") {
        controller.refreshFromCloud()
        filterManager.refreshStatus()
      }
      .help("Refresh Foqos state")

      DiagnosticsExportButton(isMenuItem: true)

      MenuActionItem(title: "Quit Foqos") {
        controller.quit()
      }
      .help("Quit Foqos")
    }
    .padding(.horizontal, -8)
  }

  private var loginItemWarning: String? {
    switch loginItemController.status {
    case .enabled:
      return nil
    case .requiresApproval:
      return "Approve Foqos in Login Items so it opens after a restart."
    default:
      return "Foqos won't open after a restart, so it can miss iPhone updates."
    }
  }

  private func setLoginEnabled(_ enabled: Bool) {
    loginError = loginItemController.setEnabled(enabled)
    if !enabled && loginError != nil && loginItemController.isRequested {
      loginError = "Foqos may still open at login. Turn it off in Login Items Settings or try again from the Foqos menu."
    }
  }

  private var updaterHelpText: String {
    if updaterController.isConfigured {
      return "Check GitHub Releases for a newer version of Foqos"
    }

    return "The Sparkle appcast and signing key have not been configured yet"
  }

  private var statusTitle: String {
    if controller.isAllowModeActive {
      return "Allow mode isn't supported on Mac"
    }

    if controller.isBlocking {
      return "\(controller.syncedRecord?.profileName ?? "Foqos") is active"
    }

    switch controller.syncedRecord?.state {
    case .active:
      return "Profile has no explicit website rules"
    case .breakActive:
      return "Foqos break is active"
    case .paused:
      return "Foqos is paused"
    default:
      return "No active Foqos profile"
    }
  }

  private var statusDetail: String {
    guard let record = controller.syncedRecord else {
      return "Waiting for an iPhone update"
    }

    return "Updated \(record.updatedAt.formatted(date: .abbreviated, time: .shortened))"
  }

  private var filterStatusSymbol: String {
    switch filterManager.status {
    case .enabled:
      return "checkmark.circle.fill"
    case .failed:
      return "xmark.circle.fill"
    case .activatingExtension, .configuringFilter:
      return "arrow.triangle.2.circlepath.circle.fill"
    case .requiresRestart:
      return "arrow.clockwise.circle.fill"
    default:
      return "exclamationmark.circle.fill"
    }
  }

  private var filterStatusTitle: String {
    switch filterManager.status {
    case .activatingExtension:
      return "Installing website blocking"
    case .approvalRequired:
      return "Approval required"
    case .configuringFilter:
      return "Waiting for filter permission"
    case .disabled:
      return "Website blocking is off"
    case .enabled:
      return "Website blocking is ready"
    case .failed:
      return "Website blocking error"
    case .notConfigured:
      return "Website blocking needs setup"
    case .requiresRestart:
      return "Restart required"
    case .unknown:
      return "Checking website blocking"
    }
  }

  private var showsSetupButton: Bool {
    switch filterManager.status {
    case .approvalRequired, .disabled, .failed, .notConfigured:
      return true
    default:
      return false
    }
  }

  private var setupButtonTitle: String {
    switch filterManager.status {
    case .approvalRequired:
      return "Approve"
    case .disabled:
      return "Enable"
    default:
      return "Set Up"
    }
  }

  private var filterStatusColor: Color {
    switch filterManager.status {
    case .enabled:
      return .green
    case .failed:
      return .red
    case .activatingExtension, .configuringFilter:
      return .blue
    default:
      return .orange
    }
  }

  private var emptyDomainMessage: String {
    "No blocked websites are active."
  }
}

struct MenuActionItem: View {
  let title: String
  var isEnabled = true
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(foregroundColor)
    .background {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(isHovered && isEnabled ? Color.accentColor : Color.clear)
    }
    .contentShape(Rectangle())
    .disabled(!isEnabled)
    .onHover { isHovered = $0 }
  }

  private var foregroundColor: Color {
    if !isEnabled {
      return .secondary
    }

    return isHovered ? .white : .primary
  }
}

#Preview {
  let filterManager = FoqosFilterManager()
  let loginItemController = FoqosLoginItemController()
  let onboardingController = FoqosOnboardingWindowController(
    filterManager: filterManager, loginItemController: loginItemController)

  MenuBarContentView()
    .environmentObject(FoqosMacController(filterManager: filterManager))
    .environmentObject(filterManager)
    .environmentObject(loginItemController)
    .environmentObject(onboardingController)
    .environmentObject(FoqosUpdaterController())
}
