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

struct MacSessionStatus {
  let state: ActiveProfileSyncRecord.State
  let countdownTarget: Date?
  let resumesAt: Date?
  let isLocked: Bool
  let hint: String
  let isWaiting: Bool

  init?(record: ActiveProfileSyncRecord?, at now: Date) {
    guard let record, let state = MacBlockingPolicy.effectiveState(for: record, at: now),
      state != .inactive
    else { return nil }
    self.state = state
    let resume =
      state == .paused ? record.pauseEndsAt : state == .breakActive ? record.breakEndsAt : nil
    resumesAt = resume.flatMap { $0 > now ? $0 : nil }
    countdownTarget =
      resumesAt ?? (state == .active ? record.endsAt.flatMap { $0 > now ? $0 : nil } : nil)
    isWaiting = state == .active && record.endsAt.map { $0 <= now } == true
    let id = record.blockingStrategyId
    let nfc = [
      "NFCBlockingStrategy", "NFCManualBlockingStrategy", "NFCTimerBlockingStrategy",
      "NFCPauseTimerBlockingStrategy", "NFCSoftUnblockBlockingStrategy",
    ].contains(id ?? "")
    let qr = [
      "QRCodeBlockingStrategy", "QRManualBlockingStrategy", "QRTimerBlockingStrategy",
      "QRPauseTimerBlockingStrategy", "QRSoftUnblockBlockingStrategy",
    ].contains(id ?? "")
    isLocked = nfc || qr
    let item = nfc ? "NFC tag" : "QR code or barcode"
    if id == "NFCPauseTimerBlockingStrategy" || id == "QRPauseTimerBlockingStrategy" {
      hint =
        state == .paused
        ? "Scan your \(item) on iPhone again to end the session."
        : "Scan your \(item) on iPhone to pause, then scan again during the pause to end."
    } else if nfc || qr {
      let action =
        id == "NFCTimerBlockingStrategy" || id == "QRTimerBlockingStrategy"
        ? "end early" : "end the session"
      hint = "Scan your \(item) on iPhone to \(action)."
    } else {
      hint = "End the session on your iPhone."
    }
  }

  static func countdownText(until target: Date, now: Date) -> String {
    let seconds = max(0, Int(ceil(target.timeIntervalSince(now))))
    if seconds >= 3600 {
      return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
}
