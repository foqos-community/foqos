import Foundation

enum SessionDeadlineCalculator {
  private static let timerStrategyIDs: Set<String> = [
    "NFCTimerBlockingStrategy", "QRTimerBlockingStrategy", "ShortcutTimerBlockingStrategy",
  ]

  static func isTimer(tag: String, strategyID: String?) -> Bool {
    timerStrategyIDs.contains(tag) || timerStrategyIDs.contains(strategyID ?? "")
  }

  static func timerEnd(start: Date, duration: TimeInterval) -> Date {
    start.addingTimeInterval(duration)
  }

  static func pauseEnd(start: Date, minutes: Int) -> Date {
    start.addingTimeInterval(TimeInterval(minutes * 60))
  }

  static func breakEnd(start: Date, minutes: Int, reusable: Bool, used: TimeInterval) -> Date {
    let allowance = TimeInterval(minutes * 60)
    return start.addingTimeInterval(reusable ? max(0, allowance - used) : allowance)
  }
}
