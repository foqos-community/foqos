import Foundation

struct ScheduleSyncRecord: Codable, Equatable {
  static let storeKey = "macScheduleSyncRecord"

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
      let startMinutes = startHour * 60 + startMinute
      let endMinutes = endHour * 60 + endMinute
      let sessionMinutes =
        calendar.component(.hour, from: start) * 60
        + calendar.component(.minute, from: start)
      let tomorrow = endMinutes <= startMinutes && sessionMinutes >= startMinutes
      guard let day = calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: start) else {
        return nil
      }
      return calendar.date(bySettingHour: endHour, minute: endMinute, second: 0, of: day)
    }
  }

  struct Occurrence: Equatable {
    let entry: Entry
    let start: Date
    let end: Date
  }

  let timeZoneIdentifier: String
  let entries: [Entry]
  private(set) var invalidEntryCount: Int = 0

  init(timeZoneIdentifier: String, entries: [Entry]) {
    self.timeZoneIdentifier = timeZoneIdentifier
    self.entries = entries
  }

  private enum CodingKeys: String, CodingKey { case timeZoneIdentifier, entries }
  private struct LossyEntry: Decodable {
    let value: Entry?
    init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    timeZoneIdentifier = try container.decode(String.self, forKey: .timeZoneIdentifier)
    let decoded = try container.decode([LossyEntry].self, forKey: .entries)
    entries = decoded.compactMap(\.value).filter(\.isValid)
    invalidEntryCount = decoded.count - entries.count
  }

  func occurrences(around now: Date, after cutoff: Date?) -> [Occurrence] {
    guard let zone = TimeZone(identifier: timeZoneIdentifier) else { return [] }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let today = calendar.startOfDay(for: now)
    return entries.filter(\.isValid).flatMap { entry in
      (-1...8).compactMap { offset -> Occurrence? in
        guard let day = calendar.date(byAdding: .day, value: offset, to: today),
          entry.weekdays.contains(calendar.component(.weekday, from: day)),
          let start = calendar.date(
            bySettingHour: entry.startHour, minute: entry.startMinute,
            second: 0, of: day),
          start > entry.eligibleAfter, start > (cutoff ?? .distantPast),
          let end = entry.endDate(for: start, calendar: calendar)
        else { return nil }
        return Occurrence(entry: entry, start: start, end: end)
      }
    }
  }

  func current(at now: Date, after cutoff: Date?) -> Occurrence? {
    let latest = occurrences(around: now, after: cutoff).filter { $0.start <= now }.sorted {
      if $0.start != $1.start { return $0.start > $1.start }
      return $0.entry.profileId.uuidString < $1.entry.profileId.uuidString
    }.first
    guard let latest, now < latest.end else { return nil }
    return latest
  }
}
