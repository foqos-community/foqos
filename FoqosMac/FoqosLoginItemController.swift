import Foundation
import ServiceManagement

/// Owns Open at Login for the Mac app. macOS is the source of truth: the status is always read
/// back from ServiceManagement, never inferred from what the user asked for.
@MainActor
final class FoqosLoginItemController: ObservableObject {
  enum SetupWarning: Equatable {
    case approval
    case cancellation
    case failure(String)
    case unavailable
  }

  struct Service {
    var status: () -> SMAppService.Status
    var register: () throws -> Void
    var unregister: () throws -> Void

    static let mainApp = Service(
      status: { SMAppService.mainApp.status },
      register: { try SMAppService.mainApp.register() },
      unregister: { try SMAppService.mainApp.unregister() }
    )
  }

  @Published private(set) var status: SMAppService.Status

  private static let optOutKey = "hasOptedOutMacOpenAtLogin"

  private let defaults: UserDefaults
  private let service: Service
  private let diagnostics: MacDiagnostics

  init(
    service: Service = .mainApp, diagnostics: MacDiagnostics = .shared,
    defaults: UserDefaults = .standard
  ) {
    self.defaults = defaults
    self.service = service
    self.diagnostics = diagnostics
    status = service.status()
    updateDiagnosticState()
  }

  var hasExplicitOptOut: Bool { defaults.bool(forKey: Self.optOutKey) }

  /// Foqos asked to open at login: either it will, or macOS is waiting for the user's approval.
  var isRequested: Bool {
    status == .enabled || status == .requiresApproval
  }

  func refresh() {
    let newStatus = service.status()
    if newStatus != status {
      diagnostics.record(
        "login_item.status_changed", "macOS reported a new Open at Login status.",
        fields: ["status": Self.diagnosticName(newStatus)])
      status = newStatus
    }
    updateDiagnosticState()
  }

  @discardableResult
  func completeFirstSetup(isCompleted: Bool = false, skip: Bool = false) -> SetupWarning? {
    guard !isCompleted else { return nil }
    refresh()
    if skip {
      _ = setEnabled(false)
      if isRequested { return .cancellation }
      return status == .notRegistered ? nil : .unavailable
    } else if !hasExplicitOptOut && !isRequested {
      let error = updateEnabled(true)
      if status == .enabled { return nil }
      if status == .requiresApproval { return .approval }
      if let error { return .failure(error) }
    }
    if status == .enabled { return nil }
    if status == .requiresApproval { return .approval }
    if hasExplicitOptOut && status == .notRegistered { return nil }
    return .unavailable
  }

  @discardableResult
  func setEnabled(_ enabled: Bool) -> String? {
    defaults.set(!enabled, forKey: Self.optOutKey)
    refresh()
    guard enabled ? !isRequested : isRequested else { return nil }
    return updateEnabled(enabled)
  }

  private func updateEnabled(_ enabled: Bool) -> String? {
    var fields = ["requested": enabled ? "on" : "off"]
    var message: String?
    do {
      if enabled { try service.register() } else { try service.unregister() }
    } catch {
      message = error.localizedDescription
      fields.merge(MacDiagnostics.errorFields(error)) { _, new in new }
    }
    status = service.status()
    if message == nil && (enabled ? !isRequested : isRequested) {
      message = "macOS did not change Open at Login. Please try again."
    }
    fields["status"] = Self.diagnosticName(status)
    if message == nil {
      diagnostics.record("login_item.updated", "Changed Open at Login.", fields: fields)
    } else {
      diagnostics.record(
        "login_item.update_failed", "macOS did not change Open at Login.", level: .error,
        fields: fields)
    }
    updateDiagnosticState()
    return message
  }

  static func diagnosticName(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled:
      return "enabled"
    case .notRegistered:
      return "notRegistered"
    case .requiresApproval:
      return "requiresApproval"
    case .notFound:
      return "notFound"
    @unknown default:
      return "unknown"
    }
  }

  private func updateDiagnosticState() {
    diagnostics.updateState("loginItem", fields: ["status": Self.diagnosticName(status)])
  }
}
