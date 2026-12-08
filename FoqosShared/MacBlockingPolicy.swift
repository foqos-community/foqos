import Foundation

enum MacBlockingPolicy {
  enum Reason: String {
    case noReadableRecord = "no_readable_record"
    case profileNotActive = "profile_not_active"
    case allowModeUnsupportedOnMac = "allow_mode_unsupported_on_mac"
    case noExplicitDomains = "no_explicit_domains"
    case activeBlockProfile = "active_block_profile"
  }

  struct Decision: Equatable {
    let rules: FilterRules
    let reason: Reason
  }

  static func effectiveState(for record: ActiveProfileSyncRecord?, at date: Date = Date())
    -> ActiveProfileSyncRecord.State?
  {
    guard let record else { return nil }
    let deadline: Date?
    switch record.state {
    case .paused: deadline = record.pauseEndsAt
    case .breakActive: deadline = record.breakEndsAt
    default: deadline = nil
    }
    if let deadline, date >= deadline { return .active }
    return record.state
  }

  static func decision(for record: ActiveProfileSyncRecord?, at date: Date = Date()) -> Decision {
    guard let record else {
      return Decision(rules: .disabled, reason: .noReadableRecord)
    }
    guard effectiveState(for: record, at: date) == .active else {
      let deadline =
        record.state == .paused
        ? record.pauseEndsAt : record.state == .breakActive ? record.breakEndsAt : nil
      let rules =
        record.domainMode == .block && deadline != nil
        ? FilterRules(isEnabled: false, domains: record.domains, resumeAt: deadline) : .disabled
      return Decision(rules: rules, reason: .profileNotActive)
    }
    guard record.domainMode == .block else {
      return Decision(rules: .disabled, reason: .allowModeUnsupportedOnMac)
    }

    let rules = FilterRules(isEnabled: true, domains: record.domains)
    return Decision(
      rules: rules, reason: rules.isEnabled ? .activeBlockProfile : .noExplicitDomains)
  }
}
