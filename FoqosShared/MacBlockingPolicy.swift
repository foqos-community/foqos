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

  struct Resolution {
    let record: ActiveProfileSyncRecord?
    let isMacScheduleActive: Bool
    let nextTransition: Date?
  }

  static func resolve(
    record: ActiveProfileSyncRecord?, schedules: ScheduleSyncRecord?, at now: Date
  ) -> Resolution {
    let phoneState = effectiveState(for: record, at: now)
    if let record, phoneState != .inactive {
      let transitions = [
        record.scheduledEndsAt,
        transitionDeadline(for: record),
      ]
      return Resolution(
        record: record, isMacScheduleActive: false,
        nextTransition: transitions.compactMap { $0 }.filter { $0 > now }.min())
    }
    let expiredEnd = record?.scheduledEndsAt.flatMap { $0 <= now ? $0 : nil }
    let finishedStart = expiredEnd.map { record?.scheduledStartsAt ?? $0 }
    let cutoff = [record?.stoppedAt, finishedStart].compactMap { $0 }.max()
    let occurrences = schedules?.occurrences(around: now, after: cutoff) ?? []
    let occurrence = ScheduleSyncRecord.current(in: occurrences, at: now)
    let nextStart = occurrences.lazy.map(\.start).filter { $0 > now }.min()
    guard let occurrence else {
      return Resolution(record: record, isMacScheduleActive: false, nextTransition: nextStart)
    }
    let entry = occurrence.entry
    let effective = ActiveProfileSyncRecord(
      profileId: entry.profileId, profileName: entry.profileName, sessionId: nil,
      domains: entry.domains, domainMode: entry.domainMode, state: .active,
      updatedAt: occurrence.start, scheduledEndsAt: occurrence.end)
    return Resolution(
      record: effective, isMacScheduleActive: true,
      nextTransition: [occurrence.end, nextStart].compactMap { $0 }.min())
  }

  static func effectiveState(for record: ActiveProfileSyncRecord?, at date: Date = Date())
    -> ActiveProfileSyncRecord.State?
  {
    guard let record else { return nil }
    if let end = record.scheduledEndsAt, date >= end { return .inactive }
    let deadline = transitionDeadline(for: record)
    if let deadline, date >= deadline { return .active }
    return record.state
  }

  static func transitionDeadline(for record: ActiveProfileSyncRecord?) -> Date? {
    switch record?.state {
    case .paused: return record?.pauseEndsAt
    case .breakActive: return record?.breakEndsAt
    default: return nil
    }
  }

  static func decision(for record: ActiveProfileSyncRecord?, at date: Date = Date()) -> Decision {
    guard let record else {
      return Decision(rules: .disabled, reason: .noReadableRecord)
    }
    guard effectiveState(for: record, at: date) == .active else {
      let deadline = transitionDeadline(for: record)
      let rules =
        record.domainMode == .block && deadline != nil
        ? FilterRules(
          isEnabled: false, domains: record.domains, resumeAt: deadline,
          scheduledEndsAt: record.scheduledEndsAt) : .disabled
      return Decision(rules: rules, reason: .profileNotActive)
    }
    guard record.domainMode == .block else {
      return Decision(rules: .disabled, reason: .allowModeUnsupportedOnMac)
    }

    let rules = FilterRules(
      isEnabled: true, domains: record.domains, scheduledEndsAt: record.scheduledEndsAt)
    return Decision(
      rules: rules, reason: rules.isEnabled ? .activeBlockProfile : .noExplicitDomains)
  }
}
