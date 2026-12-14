import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "Blocked Apps" section of the menu bar window: the Mac apps Foqos quits
/// while a synced profile's session is active.
struct MacAppSelectionView: View {
  /// The profile the iPhone last synced, used when the person hasn't picked one here.
  var defaultProfileID: UUID?

  @EnvironmentObject private var model: MacAppSettingsModel
  @State private var chosenProfileID: UUID?

  private static let visibleRowLimit = 6
  private static let rowHeight: CGFloat = 24

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      header

      if let profile = selectedProfile {
        appList(for: profile)

        MenuActionItem(title: "Add App…") {
          chooseApplications(for: profile)
        }
        .padding(.horizontal, -8)
        .help("Choose apps to quit while \(profile.name) is active")

      } else {
        Text("Start a Mac-synced profile on your iPhone once to choose its apps.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      statusMessages
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text("Blocked Apps")
        .font(.subheadline.weight(.semibold))
        .help("Listed apps are force-quit if they don't quit; unsaved work can be lost.")

      Spacer(minLength: 8)

      if model.profiles.count > 1 {
        Picker("Profile", selection: profileSelection) {
          ForEach(model.profiles) { profile in
            Text(profile.name)
              .lineLimit(1)
              .tag(profile.id)
          }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: 160)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder
  private func appList(for profile: MacAppProfile) -> some View {
    let apps = model.selections[profile.id] ?? []

    if apps.isEmpty {
      Text("No apps chosen for \(profile.name).")
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    } else if apps.count > Self.visibleRowLimit {
      ScrollView {
        rows(apps, profileID: profile.id)
      }
      .frame(height: CGFloat(Self.visibleRowLimit) * Self.rowHeight)
    } else {
      rows(apps, profileID: profile.id)
    }
  }

  private func rows(_ apps: [MacAppSelection], profileID: UUID) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(apps) { app in
        HStack(spacing: 8) {
          Label {
            Text(app.name)
              .lineLimit(1)
              .truncationMode(.middle)
          } icon: {
            Image(nsImage: Self.icon(forBundleID: app.bundleID))
              .resizable()
              .frame(width: 16, height: 16)
          }

          Spacer(minLength: 8)

          Button {
            model.removeApplication(bundleID: app.bundleID, from: profileID)
          } label: {
            Image(systemName: "minus.circle")
          }
          .buttonStyle(.borderless)
          .foregroundStyle(model.isEditingLocked(for: profileID) ? .tertiary : .secondary)
          .disabled(model.isEditingLocked(for: profileID))
          .help(
            model.isEditingLocked(for: profileID)
              ? "Remove apps after the session ends on your iPhone"
              : "Stop blocking \(app.name)"
          )
          .accessibilityLabel("Remove \(app.name)")
        }
        .frame(height: Self.rowHeight)
      }
    }
  }

  @ViewBuilder
  private var statusMessages: some View {
    if model.isPausedOrOnBreak {
      Text("Apps are allowed during the break.")
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    if let errorMessage = model.errorMessage {
      errorText(errorMessage)
    }
    if let quitFailureMessage = model.quitFailureMessage {
      errorText(quitFailureMessage)
    }

  }

  private func errorText(_ message: String) -> some View {
    Text(message)
      .font(.caption)
      .foregroundStyle(.orange)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var selectedProfile: MacAppProfile? {
    let profiles = model.profiles
    for id in [chosenProfileID, defaultProfileID].compactMap({ $0 }) {
      if let profile = profiles.first(where: { $0.id == id }) {
        return profile
      }
    }
    return profiles.first
  }

  private var profileSelection: Binding<UUID> {
    Binding(
      get: { selectedProfile?.id ?? UUID() },
      set: { chosenProfileID = $0 }
    )
  }

  private func chooseApplications(for profile: MacAppProfile) {
    // Captured before the panel opens; the model rechecks the profile and lock on return.
    let profileID = profile.id
    let model = model
    model.clearError()

    let panel = NSOpenPanel()
    panel.title = "Choose Apps to Block"
    panel.message =
      "Foqos may force-quit these apps while \(profile.name) is active. "
      + "Unsaved work may be lost."
    panel.prompt = "Add"
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false

    // The menu bar window is transient, so the panel must not depend on this view.
    Task { @MainActor in
      NSApplication.shared.activate(ignoringOtherApps: true)
      let response = await panel.begin()
      guard response == .OK, !panel.urls.isEmpty else { return }
      model.addApplications(at: panel.urls, to: profileID)
    }
  }

  private static func icon(forBundleID bundleID: String) -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      return NSWorkspace.shared.icon(forFile: url.path)
    }
    return NSWorkspace.shared.icon(for: .applicationBundle)
  }
}

#Preview("Session running") {
  let work = MacAppProfile(id: UUID(), name: "Work")
  let evening = MacAppProfile(id: UUID(), name: "Evening")

  MacAppSelectionView(defaultProfileID: work.id)
    .environmentObject(
      MacAppSettingsModel.preview(
        profiles: [work, evening],
        selections: [
          work.id: [
            MacAppSelection(bundleID: "com.example.chat", name: "Chat"),
            MacAppSelection(bundleID: "com.example.games", name: "Games"),
          ]
        ],
        lockedProfileID: work.id,
        isEnforcing: true
      )
    )
    .padding(16)
    .frame(width: 360)
}

#Preview("No profile yet") {
  MacAppSelectionView()
    .environmentObject(
      MacAppSettingsModel.preview(
        profiles: [], selections: [:], lockedProfileID: nil, isEnforcing: false)
    )
    .padding(16)
    .frame(width: 360)
}
