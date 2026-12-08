import CryptoKit
import Foundation

@objc protocol FilterStatusProtocol {
  func appliedRulesDigest(reply: @escaping (String?) -> Void)
}

enum FilterStatusIdentity {
  static let extensionIdentifier = "dev.ambitionsoftware.foqos.mac.filter"
  static func requirement(identifier: String, team: String) -> String? {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
    guard !identifier.isEmpty, !team.isEmpty,
      identifier.unicodeScalars.allSatisfy(allowed.contains),
      team.unicodeScalars.allSatisfy(allowed.contains)
    else { return nil }
    return
      "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
  }
}

extension FilterRules {
  var digest: String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(self) else { return nil }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

struct AppliedRulesState {
  private(set) var generation = 0
  private(set) var isApplied = false

  mutating func invalidate() {
    generation += 1
    isApplied = false
  }

  mutating func receive(_ digest: String?, expected: String?, generation: Int) {
    guard generation == self.generation else { return }
    isApplied = digest != nil && expected != nil && digest == expected
  }
}
