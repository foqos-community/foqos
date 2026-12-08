import Darwin
import Foundation
import SwiftPublicSuffixList

struct FilterRules: Codable, Equatable {
  static let vendorConfigurationKey = "filterRules"
  static let disabled = FilterRules(isEnabled: false, domains: [])

  let isEnabled: Bool
  let domains: [String]

  init(isEnabled: Bool, domains: [String]) {
    let normalizedDomains = Self.normalize(domains)

    self.isEnabled = isEnabled && !normalizedDomains.isEmpty
    self.domains = normalizedDomains
  }

  func shouldBlock(_ hostname: String) -> Bool {
    guard let normalizedHostname = Self.normalizeHostname(hostname) else {
      return false
    }

    return domains.contains {
      normalizedHostname == $0 || normalizedHostname.hasSuffix(".\($0)")
    }
  }

  static func normalize(_ domains: [String]) -> [String] {
    Array(Set(domains.compactMap(normalize))).sorted()
  }

  // Adapted from Zone's DomainRule; see FoqosShared/Zone-LICENSE.txt.
  private static func normalize(_ domain: String) -> String? {
    let value = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let candidate = value.contains("://") ? value : "https://" + value
    guard let components = URLComponents(string: candidate),
      ["http", "https"].contains(components.scheme), components.user == nil,
      components.password == nil, components.port == nil, components.query == nil,
      components.fragment == nil, var host = components.url?.host?.lowercased()
    else { return nil }

    // An empty port is represented as nil by URLComponents, so check the authority too.
    let authority = candidate.components(separatedBy: "://")[1]
      .prefix { !"/?#".contains($0) }
    guard !authority.contains(":") else { return nil }
    if host.hasPrefix("*.") { host.removeFirst(2) }
    while host.hasSuffix(".") { host.removeLast() }
    // Unlisted private suffixes cannot be distinguished from registrable domains.
    while host.hasPrefix("www."), host.dropFirst(4).contains("."),
      PublicSuffixList.match(String(host.dropFirst(4)))?.isRestricted != true
    {
      host.removeFirst(4)
    }
    var address = in_addr()
    guard inet_aton(host, &address) == 0 else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    guard host.utf8.count <= 253, labels.count >= 2,
      labels.allSatisfy({ label in
        !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-")
          && !label.hasSuffix("-") && label.unicodeScalars.allSatisfy { allowed.contains($0) }
      }), !labels.allSatisfy({ $0.allSatisfy(\.isNumber) })
    else { return nil }
    return host
  }

  private static func normalizeHostname(_ domain: String) -> String? {
    var normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    while normalized.hasSuffix(".") {
      normalized.removeLast()
    }

    return normalized.isEmpty ? nil : normalized
  }
}
