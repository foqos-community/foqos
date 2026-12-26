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

  static func decision(for record: ActiveProfileSyncRecord?) -> Decision {
    guard let record else {
      return Decision(rules: .disabled, reason: .noReadableRecord)
    }
    guard record.state == .active else {
      return Decision(rules: .disabled, reason: .profileNotActive)
    }
    guard record.domainMode == .block else {
      return Decision(rules: .disabled, reason: .allowModeUnsupportedOnMac)
    }

    let rules = FilterRules(isEnabled: true, domains: record.domains)
    return Decision(
      rules: rules, reason: rules.isEnabled ? .activeBlockProfile : .noExplicitDomains)
  }
}
