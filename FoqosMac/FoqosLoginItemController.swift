import Foundation
import ServiceManagement

/// Owns Open at Login for the Mac app. macOS is the source of truth: the status is always read
/// back from ServiceManagement, never inferred from what the user asked for.
@MainActor
final class FoqosLoginItemController: ObservableObject {
  enum SetupWarning: Equatable {
    case approval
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
  @Published private(set) var errorMessage: String?

  private static let optOutKey = "hasOptedOutMacOpenAtLogin"

  private let defaults: UserDefaults
  private let service: Service
  private let diagnostics: MacDiagnostics
  private var errorFields: [String: String] = [:]
  private var failedRequest: Bool?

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
    if let failedRequest,
      (failedRequest && newStatus == .enabled) || (!failedRequest && newStatus == .notRegistered)
    {
      errorMessage = nil
      errorFields = [:]
      self.failedRequest = nil
    }
    updateDiagnosticState()
  }

  @discardableResult
  func completeFirstSetup(isCompleted: Bool = false) -> SetupWarning? {
    guard !isCompleted, !hasExplicitOptOut else { return nil }
    if !isRequested {
      updateEnabled(true)
    }
    if status == .enabled { return nil }
    if let errorMessage { return .failure(errorMessage) }
    if status == .requiresApproval { return .approval }
    return .unavailable
  }

  func setEnabled(_ enabled: Bool) {
    defaults.set(!enabled, forKey: Self.optOutKey)
    updateEnabled(enabled)
  }

  private func updateEnabled(_ enabled: Bool) {
    var fields = ["requested": enabled ? "on" : "off"]
    do {
      if enabled {
        try service.register()
      } else {
        try service.unregister()
      }
      errorMessage = nil
      errorFields = [:]
      failedRequest = nil
    } catch {
      failedRequest = enabled
      errorMessage = error.localizedDescription
      errorFields = MacDiagnostics.errorFields(error)
      fields.merge(errorFields) { _, new in new }
    }
    status = service.status()
    fields["status"] = Self.diagnosticName(status)
    if errorMessage == nil {
      diagnostics.record("login_item.updated", "Changed Open at Login.", fields: fields)
    } else {
      diagnostics.record(
        "login_item.update_failed", "macOS did not change Open at Login.", level: .error,
        fields: fields)
    }
    updateDiagnosticState()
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
    diagnostics.updateState(
      "loginItem", fields: errorFields.merging(["status": Self.diagnosticName(status)]) { $1 })
  }
}
