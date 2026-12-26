import Darwin
import Foundation

enum WebFlowDecision: Equatable {
  case allow
  case drop
  case inspectData

  static let secureWebPorts: Set<String> = ["443", "8443"]
  static let webPorts: Set<String> = secureWebPorts.union(["80", "8080"])

  static func evaluate(
    hostname: String?, port: String, socketProtocol: Int32, rules: FilterRules
  ) -> Self {
    guard webPorts.contains(port) else { return .allow }
    guard rules.isEnabled || (secureWebPorts.contains(port) && socketProtocol == IPPROTO_TCP) else {
      return .allow
    }

    if let hostname, shouldBlock(hostname, rules: rules) {
      return .drop
    }

    switch socketProtocol {
    case IPPROTO_TCP:
      // Socket metadata can name a CDN while the TLS handshake names the requested site.
      return .inspectData
    case IPPROTO_UDP where secureWebPorts.contains(port) && hostname == nil:
      return .drop
    default:
      return .allow
    }
  }

  static func shouldBlock(_ hostname: String, rules: FilterRules) -> Bool {
    rules.isEnabled && rules.shouldBlock(hostname)
  }
}

struct TrackedWebFlows<Flow> {
  // Zone uses an 8,192-entry bound for tracked flows.
  static var maximumCount: Int { 8_192 }

  private struct Entry {
    let flow: Flow
    var name: String?
  }

  private var entries: [UUID: Entry] = [:]

  var count: Int { entries.count }

  mutating func track(_ flow: Flow, name: String?, for id: UUID) {
    guard entries[id] != nil || entries.count < Self.maximumCount else { return }
    entries[id] = Entry(flow: flow, name: Self.observedName(name))
  }

  mutating func learn(_ name: String, for id: UUID) {
    entries[id]?.name = Self.observedName(name)
  }

  private static func observedName(_ name: String?) -> String? {
    guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    return name
  }

  mutating func remove(_ id: UUID) {
    entries.removeValue(forKey: id)
  }

  mutating func removeAll() {
    entries.removeAll()
  }

  mutating func removeFlowsToClose(from old: FilterRules, to new: FilterRules) -> [Flow] {
    guard new.isEnabled && old != new else { return [] }
    let ids = entries.compactMap { id, entry -> UUID? in
      guard let name = entry.name else {
        return old.isEnabled ? nil : id
      }
      return new.shouldBlock(name) && !(old.isEnabled && old.shouldBlock(name)) ? id : nil
    }
    return ids.compactMap { entries.removeValue(forKey: $0)?.flow }
  }
}
