import AppKit
import SwiftUI

/// The menu's "Open Tabs" section. It takes plain values so it can render fixture states
/// without talking to a browser.
struct BrowserTabControlsView: View {
  let installed: [SupportedBrowser]
  let access: [String: BrowserAccess]
  let requestAccess: (SupportedBrowser) -> Void
  let openAutomationSettings: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Open Tabs")
        .font(.subheadline.weight(.semibold))

      ForEach(installed) { browser in
        BrowserTabControlRow(
          browser: browser,
          access: access[browser.id] ?? .checking,
          requestAccess: { requestAccess(browser) },
          openAutomationSettings: openAutomationSettings
        )
      }

      Text("Blocked tabs switch to a Foqos page.")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
  }
}

private struct BrowserTabControlRow: View {
  let browser: SupportedBrowser
  let access: BrowserAccess
  let requestAccess: () -> Void
  let openAutomationSettings: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Label {
        Text(browser.name)
      } icon: {
        Group {
          if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
              .resizable()
              .interpolation(.high)
          } else {
            Image(systemName: "globe")
          }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
      }
      .lineLimit(1)

      Spacer(minLength: 8)

      status
    }
  }

  @ViewBuilder
  private var status: some View {
    switch access {
    case .connected:
      Label("Connected", systemImage: "checkmark.circle.fill")
        .labelStyle(.titleAndIcon)
        .font(.caption)
        .foregroundStyle(.secondary)
        .symbolRenderingMode(.multicolor)
    case .notRunning:
      HStack(spacing: 6) {
        Text("Not running")
          .font(.caption)
          .foregroundStyle(.secondary)
        actionButton("Open and Allow", action: requestAccess)
          .help("Open \(browser.name) in the background and ask to let Foqos switch blocked tabs")
      }
    case .notDetermined:
      actionButton("Allow", action: requestAccess)
        .help("Let Foqos switch blocked \(browser.name) tabs to a Foqos page")
    case .checking:
      HStack(spacing: 6) {
        ProgressView()
          .controlSize(.small)
        Text("Checking…")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    case .denied:
      actionButton("Open Settings", action: openAutomationSettings)
        .help("Allow Foqos to control \(browser.name) in Privacy & Security › Automation")
    case .failed(let code):
      // An OSStatus identifier: keep it ungrouped so it matches logs and documentation.
      Text("Not responding (\(String(code)))")
        .font(.caption)
        .foregroundStyle(.orange)
    }
  }

  // Bordered, like the menu's filter setup button, so actions don't read as status text.
  private func actionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .buttonStyle(.bordered)
      .controlSize(.small)
  }
}

#Preview("Open Tabs states") {
  let browsers = Array(SupportedBrowser.all.prefix(6))
  let states: [BrowserAccess] = [
    .connected, .notDetermined, .notRunning, .checking, .denied, .failed(-1712),
  ]

  BrowserTabControlsView(
    installed: browsers,
    access: Dictionary(uniqueKeysWithValues: zip(browsers.map(\.id), states)),
    requestAccess: { _ in },
    openAutomationSettings: {}
  )
  .padding(16)
  .frame(width: 360)
}
