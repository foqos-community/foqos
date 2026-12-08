import SwiftUI

struct MenuBarContentView: View {
  @EnvironmentObject private var controller: FoqosMacController
  @EnvironmentObject private var filterManager: FoqosFilterManager
  @EnvironmentObject private var onboardingController: FoqosOnboardingWindowController
  @EnvironmentObject private var updaterController: FoqosUpdaterController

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
    .onAppear {
      filterManager.refreshStatus()
    }
  }

  private var statusHeader: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let session = MacSessionStatus(record: controller.syncedRecord, at: context.date)
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: controller.isBlocking ? "hourglass.circle.fill" : "hourglass.circle")
          .font(.title)
          .foregroundStyle(controller.isBlocking ? .blue : .secondary)

        VStack(alignment: .leading, spacing: 3) {
          if let session {
            HStack {
              Text(controller.syncedRecord?.profileName ?? "Foqos").font(.headline)
              Spacer()
              if session.isLocked {
                Label("Locked", systemImage: "lock.fill")
                  .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
              }
            }
            if let target = session.countdownTarget {
              Text(MacSessionStatus.countdownText(until: target, now: context.date))
                .font(.system(size: 28, weight: .light, design: .rounded).monospacedDigit())
                .foregroundStyle(session.state == .active ? Color.primary : Color.secondary)
            }
            if let resume = session.resumesAt {
              Text(
                "\(resumeDescription(for: session)) at \(resume.formatted(date: .omitted, time: .shortened))"
              )
              .font(.caption).foregroundStyle(.secondary)
            } else if session.isWaiting {
              Text("Waiting for your iPhone to end the session")
                .font(.caption).foregroundStyle(.secondary)
            } else if session.state == .active, let target = session.countdownTarget {
              Text("Until \(target.formatted(date: .omitted, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
            } else if session.state == .paused || session.state == .breakActive {
              Text(session.state == .paused ? "Foqos is paused" : "Foqos break is active")
                .font(.caption).foregroundStyle(.secondary)
            }
            Text(session.hint).font(.caption).foregroundStyle(.secondary)
            if controller.syncedRecord?.domainMode == .allowOnly {
              Text("Allow mode isn't supported on Mac")
                .font(.caption).foregroundStyle(.orange)
            } else if FilterRules.normalize(controller.syncedRecord?.domains ?? []).isEmpty {
              Text("Profile has no explicit website rules")
                .font(.caption).foregroundStyle(.orange)
            }
          } else {
            Text(statusTitle).font(.headline)
            Text(statusDetail).font(.caption).foregroundStyle(.secondary)
          }
          if !controller.isICloudAvailable {
            Text("Sign in to iCloud to receive iPhone updates.")
              .font(.caption).foregroundStyle(.orange)
          }
        }
        Spacer(minLength: 0)
      }
    }
  }

  private func resumeDescription(for session: MacSessionStatus) -> String {
    if controller.syncedRecord?.domainMode == .block,
      !FilterRules.normalize(controller.syncedRecord?.domains ?? []).isEmpty,
      filterManager.status == .enabled
    {
      return "Blocking resumes"
    }
    return session.state == .breakActive ? "Break ends" : "Pause ends"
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

    switch controller.effectiveState {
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
  let onboardingController = FoqosOnboardingWindowController(filterManager: filterManager)

  MenuBarContentView()
    .environmentObject(FoqosMacController(filterManager: filterManager))
    .environmentObject(filterManager)
    .environmentObject(onboardingController)
    .environmentObject(FoqosUpdaterController())
}
