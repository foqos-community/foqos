import AppKit
import Foundation

struct MacAppProfile: Codable, Equatable, Identifiable {
  let id: UUID
  let name: String
}

struct MacAppSelection: Codable, Equatable, Identifiable {
  let bundleID: String
  let name: String
  var id: String { bundleID.lowercased() }

  static func deduplicated(_ selections: [Self]) -> [Self] {
    var seen = Set<String>()
    return selections.filter { seen.insert($0.id).inserted }
  }
}

@MainActor
final class MacAppSettingsModel: ObservableObject {
  private struct DataModel: Codable {
    static let currentVersion = 1
    var version: Int = currentVersion
    var profiles: [MacAppProfile] = []
    var selections: [UUID: [MacAppSelection]] = [:]

    init(profiles: [MacAppProfile], selections: [UUID: [MacAppSelection]]) {
      self.profiles = profiles
      self.selections = selections
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      version = try container.decode(Int.self, forKey: .version)
      guard version == Self.currentVersion else {
        throw DecodingError.dataCorruptedError(
          forKey: .version, in: container, debugDescription: "Unsupported app settings version")
      }
      profiles = try container.decode([MacAppProfile].self, forKey: .profiles)
      selections = try container.decode([UUID: [MacAppSelection]].self, forKey: .selections)
    }
  }

  static let storageKey = "macAppSelections.v1"
  @Published private(set) var profiles: [MacAppProfile] = []
  @Published private(set) var selections: [UUID: [MacAppSelection]] = [:]
  @Published private(set) var lockedProfileID: UUID?
  @Published private(set) var isLockUnidentified = false
  @Published private(set) var isEnforcing = false
  @Published private(set) var isPausedOrOnBreak = false
  @Published private(set) var errorMessage: String?
  @Published private(set) var quitFailureMessage: String?
  var onChange: (() -> Void)?

  private let defaults: UserDefaults?
  private var isReadable = true
  private var enforcementSessionID: String?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let value = defaults.object(forKey: Self.storageKey) {
      guard let data = value as? Data,
        let decoded = try? JSONDecoder().decode(DataModel.self, from: data)
      else {
        isReadable = false
        errorMessage = "Couldn't read saved Mac app settings."
        return
      }
      profiles = decoded.profiles
      selections = decoded.selections.mapValues(MacAppSelection.deduplicated)
    }
  }

  private init(preview: Void) { defaults = nil }

  static func preview(
    profiles: [MacAppProfile], selections: [UUID: [MacAppSelection]],
    lockedProfileID: UUID?, isEnforcing: Bool, errorMessage: String? = nil,
    isPausedOrOnBreak: Bool = false, quitFailureMessage: String? = nil
  ) -> MacAppSettingsModel {
    let model = MacAppSettingsModel(preview: ())
    model.profiles = profiles
    model.selections = selections
    model.lockedProfileID = lockedProfileID
    model.isEnforcing = isEnforcing
    model.isPausedOrOnBreak = isPausedOrOnBreak
    model.errorMessage = errorMessage
    model.quitFailureMessage = quitFailureMessage
    return model
  }

  static func isProtected(_ bundleID: String) -> Bool {
    let id = bundleID.lowercased()
    return id.hasPrefix("dev.ambitionsoftware.foqos")
      || id == Bundle.main.bundleIdentifier?.lowercased()
      || [
        "com.apple.finder", "com.apple.loginwindow", "com.apple.systempreferences",
        "com.apple.securityagent",
      ].contains(id)
  }

  func observe(profileID: UUID?, name: String?) {
    guard isReadable, let profileID, let name, !name.isEmpty else { return }
    let profile = MacAppProfile(id: profileID, name: name)
    if let index = profiles.firstIndex(where: { $0.id == profileID }) {
      guard profiles[index] != profile else { return }
      profiles[index] = profile
    } else {
      profiles.append(profile)
    }
    save()
  }

  func isEditingLocked(for profileID: UUID) -> Bool {
    isLockUnidentified || lockedProfileID == profileID
  }

  func setState(
    isLocked: Bool, profileID: UUID?, isEnforcing: Bool, isPausedOrOnBreak: Bool = false,
    sessionID: String? = nil
  ) {
    let newLockedProfileID = isLocked ? profileID : nil
    if !isEnforcing || lockedProfileID != newLockedProfileID
      || enforcementSessionID != sessionID
    {
      quitFailureMessage = nil
    }
    lockedProfileID = newLockedProfileID
    isLockUnidentified = isLocked && profileID == nil
    self.isEnforcing = isEnforcing
    self.isPausedOrOnBreak = isPausedOrOnBreak
    enforcementSessionID = sessionID
  }

  static func isSystemService(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    let applications = "/System/Library/CoreServices/Applications"
    if path == applications || path.hasPrefix(applications + "/") { return false }
    return path == "/System/Library" || path.hasPrefix("/System/Library/")
  }

  private static func flag(_ key: String, in bundle: Bundle) -> Bool {
    let value = bundle.object(forInfoDictionaryKey: key)
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? NSString { return string.boolValue }
    return false
  }

  static func selectableBundle(at url: URL) -> Bundle? {
    guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
      bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
      let id = bundle.bundleIdentifier, !id.isEmpty, !flag("LSBackgroundOnly", in: bundle)
    else { return nil }
    return bundle
  }

  func addApplications(at urls: [URL], to profileID: UUID) {
    guard isReadable, profiles.contains(where: { $0.id == profileID }) else {
      errorMessage = "Couldn't update Mac app settings."
      return
    }
    var rejectedNames: [String] = []
    for url in urls {
      let resolved = url.resolvingSymlinksInPath().standardizedFileURL
      guard !Self.isSystemService(resolved), let bundle = Self.selectableBundle(at: resolved),
        let id = bundle.bundleIdentifier, !Self.isProtected(id)
      else {
        let name = url.deletingPathExtension().lastPathComponent
        rejectedNames.append(name.isEmpty ? "An app" : name)
        continue
      }
      let name =
        (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? resolved.deletingPathExtension().lastPathComponent
      if !(selections[profileID] ?? []).contains(where: { $0.id == id.lowercased() }) {
        selections[profileID, default: []].append(MacAppSelection(bundleID: id, name: name))
      }
    }
    if !rejectedNames.isEmpty {
      let names = ListFormatter.localizedString(byJoining: rejectedNames)
      errorMessage = "Couldn't add \(names)."
    }
    save()
    onChange?()
  }

  func removeApplication(bundleID: String, from profileID: UUID) {
    guard isReadable, !isEditingLocked(for: profileID),
      profiles.contains(where: { $0.id == profileID })
    else {
      errorMessage =
        isEditingLocked(for: profileID)
        ? "End the session on your iPhone to remove apps." : "Couldn't update Mac app settings."
      return
    }
    selections[profileID]?.removeAll { $0.id == bundleID.lowercased() }
    save()
    onChange?()
  }

  func clearError() {
    errorMessage = nil
  }
  func setQuitFailure(_ hasFailure: Bool) {
    quitFailureMessage = hasFailure ? "Couldn't quit a blocked app." : nil
  }

  private func save() {
    guard isReadable, let defaults else { return }
    do {
      defaults.set(
        try JSONEncoder().encode(DataModel(profiles: profiles, selections: selections)),
        forKey: Self.storageKey)
    } catch {
      errorMessage = "Couldn't save Mac app settings."
    }
  }
}
