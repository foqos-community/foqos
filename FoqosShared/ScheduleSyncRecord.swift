import Foundation

struct ScheduleSyncRecord: Codable, Equatable {
  static let storeKey = "macScheduleSyncRecord"
  static let currentVersion = 1

  struct Entry: Codable, Equatable {
    let profileId: UUID
    let profileName: String
    let domains: [String]
    let domainMode: ActiveProfileSyncRecord.DomainMode
    let weekdays: [Int]
    let startHour: Int
    let startMinute: Int
    let endHour: Int
    let endMinute: Int
    let eligibleAfter: Date

    var isValid: Bool {
      !weekdays.isEmpty && weekdays.allSatisfy { (1...7).contains($0) }
        && (0...23).contains(startHour) && (0...23).contains(endHour)
        && (0...59).contains(startMinute) && (0...59).contains(endMinute)
    }

    func endDate(for start: Date, calendar: Calendar) -> Date? {
      ScheduleDateMath.endDate(
        for: start, startHour: startHour, startMinute: startMinute, endHour: endHour,
        endMinute: endMinute, calendar: calendar)
    }
  }

  struct OrderKey: Codable, Equatable, Comparable {
    let start: Date
    let profileId: UUID

    static func < (lhs: OrderKey, rhs: OrderKey) -> Bool {
      if lhs.start != rhs.start { return lhs.start < rhs.start }
      return lhs.profileId.uuidString > rhs.profileId.uuidString
    }
  }

  struct Occurrence: Equatable {
    let entry: Entry
    let start: Date
    let end: Date

    var order: OrderKey { OrderKey(start: start, profileId: entry.profileId) }
  }

  let version: Int
  let timeZoneIdentifier: String
  let entries: [Entry]
  let consumedOrder: OrderKey?
  private(set) var invalidEntryCount: Int = 0

  init(timeZoneIdentifier: String, entries: [Entry], consumedOrder: OrderKey? = nil) {
    self.version = Self.currentVersion
    self.timeZoneIdentifier = timeZoneIdentifier
    self.consumedOrder = consumedOrder
    self.entries = entries.filter(\.isValid)
    self.invalidEntryCount = entries.count - self.entries.count
  }

  private enum CodingKeys: String, CodingKey {
    case version, timeZoneIdentifier, entries, consumedOrder
  }
  private struct LossyEntry: Decodable {
    let value: Entry?
    init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
    guard version == Self.currentVersion else {
      throw DecodingError.dataCorruptedError(
        forKey: .version, in: container, debugDescription: "Unsupported schedule version")
    }
    timeZoneIdentifier = try container.decode(String.self, forKey: .timeZoneIdentifier)
    consumedOrder = try container.decodeIfPresent(OrderKey.self, forKey: .consumedOrder)
    let decoded = try container.decode([LossyEntry].self, forKey: .entries)
    entries = decoded.compactMap(\.value).filter(\.isValid)
    invalidEntryCount = decoded.count - entries.count
  }

  func applicableOrder(at now: Date) -> OrderKey? {
    guard let order = consumedOrder, order.start <= now,
      let zone = TimeZone(identifier: timeZoneIdentifier)
    else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let today = calendar.startOfDay(for: now)
    guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
      order.start >= yesterday
    else { return nil }
    return order
  }

  func consumedOrder(at now: Date, from occurrences: [Occurrence]) -> OrderKey? {
    let latest = occurrences.filter { $0.start <= now }.map(\.order).max()
    return [applicableOrder(at: now), latest].compactMap { $0 }.max()
  }

  func occurrences(around now: Date, after cutoff: Date?) -> [Occurrence] {
    guard let zone = TimeZone(identifier: timeZoneIdentifier) else { return [] }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let today = calendar.startOfDay(for: now)
    let floor = applicableOrder(at: now)
    return entries.flatMap { entry in
      (-1...8).compactMap { offset -> Occurrence? in
        guard let day = calendar.date(byAdding: .day, value: offset, to: today),
          entry.weekdays.contains(calendar.component(.weekday, from: day)),
          let start = calendar.date(
            bySettingHour: entry.startHour, minute: entry.startMinute,
            second: 0, of: day),
          ScheduleDateMath.isEligible(start, threshold: entry.eligibleAfter),
          start > (cutoff ?? .distantPast),
          let end = entry.endDate(for: start, calendar: calendar)
        else { return nil }
        let occurrence = Occurrence(entry: entry, start: start, end: end)
        guard floor.map({ occurrence.order >= $0 }) ?? true else { return nil }
        return occurrence
      }
    }
  }

  static func current(in occurrences: [Occurrence], at now: Date) -> Occurrence? {
    let latest = occurrences.filter { $0.start <= now }.max { $0.order < $1.order }
    guard let latest, now < latest.end else { return nil }
    return latest
  }

  func current(at now: Date, after cutoff: Date?) -> Occurrence? {
    Self.current(in: occurrences(around: now, after: cutoff), at: now)
  }
}
