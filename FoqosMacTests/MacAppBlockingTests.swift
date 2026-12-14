import AppKit
import XCTest

@MainActor
final class MacAppBlockingTests: XCTestCase {
  final class FakeApp: MacRunningApplication {
    var bundleIdentifier: String? = "example.slack"
    var processIdentifier: pid_t = 42
    var identity = UUID()
    var isTerminated = false
    var activationPolicy: NSApplication.ActivationPolicy = .regular
    var isUserFacing = true
    var metadataReads = 0
    var applicationURL: URL? = URL(fileURLWithPath: "/Applications/Slack.app")
    var terminateCount = 0
    var forceCount = 0
    var onForce: (() -> Void)?
    func isSameApplication(as other: any MacRunningApplication) -> Bool {
      (other as? FakeApp)?.identity == identity
    }
    func isUserFacingApplication(at url: URL) -> Bool {
      metadataReads += 1
      return isUserFacing
    }
    func terminate() -> Bool {
      terminateCount += 1
      return true
    }
    func forceTerminate() -> Bool {
      forceCount += 1
      onForce?()
      return true
    }
  }

  private func makeBundle(
    in root: URL, name: String, identifier: String, flags: [String: Any] = [:]
  ) throws -> URL {
    let app = root.appendingPathComponent("\(name).app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = [
      "CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundlePackageType": "APPL",
    ]
    info.merge(flags) { _, new in new }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return app
  }

  func testSelectedAppStillBlocksAfterBundleIDCasingChanges() {
    let app = FakeApp()
    app.bundleIdentifier = "com.example.chat"
    let blocker = MacAppBlocker(runningApplications: { [app] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["com.Example.Chat"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testCaseEquivalentPickerIDsAreDeduplicatedAfterReloadAndRemovable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try makeBundle(in: root, name: "First", identifier: "com.Example.Chat")
    let second = try makeBundle(in: root, name: "Second", identifier: "com.example.chat")
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: id, name: "Work")
    model.addApplications(at: [first], to: id)
    let reloaded = MacAppSettingsModel(defaults: defaults)
    XCTAssertEqual(reloaded.selections[id]?.count, 1)
    reloaded.addApplications(at: [second], to: id)
    XCTAssertEqual(reloaded.selections[id]?.count, 1)
    reloaded.removeApplication(bundleID: "com.example.chat", from: id)
    XCTAssertEqual(MacAppSettingsModel(defaults: defaults).selections[id]?.count, 0)

    let otherID = UUID()
    let legacy: [String: Any] = [
      "version": 1,
      "profiles": [
        ["id": id.uuidString, "name": "Work"], ["id": otherID.uuidString, "name": "Home"],
      ],
      "selections": [
        id.uuidString,
        [
          ["bundleID": "com.Example.Chat", "name": "Original"],
          ["bundleID": "COM.EXAMPLE.CHAT", "name": "Duplicate"],
        ],
        otherID.uuidString, [["bundleID": "COM.EXAMPLE.CHAT", "name": "Home app"]],
      ],
    ]
    defaults.set(
      try JSONSerialization.data(withJSONObject: legacy), forKey: MacAppSettingsModel.storageKey)
    let restored = MacAppSettingsModel(defaults: defaults)
    XCTAssertEqual(restored.selections[id]?.map(\.name), ["Original"])
    XCTAssertEqual(restored.selections[otherID]?.map(\.name), ["Home app"])
    restored.removeApplication(bundleID: "com.example.chat", from: id)
    let afterRemoval = MacAppSettingsModel(defaults: defaults)
    XCTAssertEqual(afterRemoval.selections[id]?.count, 0)
    XCTAssertEqual(afterRemoval.selections[otherID]?.map(\.name), ["Home app"])
  }

  func testDistinctWrappersForSameProcessAreDeduplicated() {
    let first = FakeApp()
    let second = FakeApp()
    second.identity = first.identity
    let blocker = MacAppBlocker(runningApplications: { [first] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    blocker.consider(second)
    XCTAssertEqual(first.terminateCount, 1)
    XCTAssertEqual(second.terminateCount, 0)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testReusedPIDDoesNotReceiveOldProcessWork() async {
    let first = FakeApp()
    let replacement = FakeApp()
    let firstSleep = expectation(description: "first pending quit")
    let secondSleep = expectation(description: "replacement pending quit")
    var continuations: [CheckedContinuation<Void, Error>] = []
    let blocker = MacAppBlocker(
      runningApplications: { [first] },
      sleep: {
        try await withCheckedThrowingContinuation { continuation in
          continuations.append(continuation)
          if continuations.count == 1 { firstSleep.fulfill() } else { secondSleep.fulfill() }
        }
      }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await fulfillment(of: [firstSleep], timeout: 1)
    let oldTask = blocker.pendingQuitTasks[0]
    first.isTerminated = true
    blocker.consider(replacement)
    await fulfillment(of: [secondSleep], timeout: 1)
    let replacementTask = blocker.pendingQuitTasks[0]
    continuations[0].resume()
    await oldTask.value
    blocker.consider(replacement)
    XCTAssertEqual(replacement.terminateCount, 1)
    XCTAssertEqual(first.forceCount, 0)
    XCTAssertEqual(replacement.forceCount, 0)
    replacement.isTerminated = true
    continuations[1].resume()
    await replacementTask.value
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testObservedMenuBarLaunchAndActivationAreDeduplicated() async {
    let app = FakeApp()
    app.activationPolicy = .accessory
    var apps: [any MacRunningApplication] = []
    var changed: (() -> Void)?
    var stopped = false
    let observed = expectation(description: "observed accessory launch")
    var blocker: MacAppBlocker? = MacAppBlocker(
      runningApplications: {
        if !apps.isEmpty { observed.fulfill() }
        return apps
      },
      observeChanges: { callback in
        changed = callback
        return {
          stopped = true
          changed = nil
        }
      })
    blocker?.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    apps = [app]
    changed?()
    await fulfillment(of: [observed], timeout: 1)
    XCTAssertEqual(app.terminateCount, 1)
    blocker?.update(profileID: nil, sessionID: nil, bundleIDs: [])
    blocker = nil
    XCTAssertTrue(stopped)
  }

  func testAcceptedForceQuitIsVerifiedAndDeduplicated() async {
    for scenario in [
      "failure", "cancel", "exit", "policy", "verificationCancel", "verificationExit",
    ] {
      let app = FakeApp()
      app.activationPolicy = .accessory
      let firstSleep = expectation(description: "grace period \(scenario)")
      let needsVerification = ["failure", "verificationCancel", "verificationExit"].contains(
        scenario)
      let secondSleep =
        needsVerification ? expectation(description: "verification period \(scenario)") : nil
      var continuations: [CheckedContinuation<Void, Error>] = []
      var isCurrent = true
      var failures = 0
      var running: [any MacRunningApplication] = [app]
      let blocker = MacAppBlocker(
        runningApplications: { running },
        sleep: {
          try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            if continuations.count == 1 {
              firstSleep.fulfill()
            } else if let secondSleep {
              secondSleep.fulfill()
            } else {
              continuation.resume()
            }
          }
        }, onFailure: { failures += 1 }, isCurrent: { isCurrent })
      let profile = UUID()
      blocker.update(profileID: profile, sessionID: "one", bundleIDs: ["example.slack"])
      let task = blocker.pendingQuitTasks[0]
      await fulfillment(of: [firstSleep], timeout: 1)
      blocker.consider(app)
      XCTAssertEqual(app.terminateCount, 1)
      if scenario == "cancel" {
        running = []
        blocker.update(profileID: UUID(), sessionID: "replacement", bundleIDs: ["example.slack"])
      } else if scenario == "exit" {
        app.isTerminated = true
      } else if scenario == "policy" {
        isCurrent = false
      }
      continuations[0].resume()
      if let secondSleep {
        await fulfillment(of: [secondSleep], timeout: 1)
        XCTAssertEqual(app.forceCount, 1)
        blocker.consider(app)
        XCTAssertEqual(app.terminateCount, 1)
        if scenario == "verificationCancel" {
          running = []
          blocker.update(profileID: UUID(), sessionID: "replacement", bundleIDs: ["example.slack"])
        } else if scenario == "verificationExit" {
          app.isTerminated = true
        }
        continuations[1].resume()
      }
      await task.value
      XCTAssertEqual(
        app.forceCount,
        ["failure", "verificationCancel", "verificationExit"].contains(scenario) ? 1 : 0)
      XCTAssertEqual(failures, scenario == "failure" ? 1 : 0)
      blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    }

    let app = FakeApp()
    app.activationPolicy = .accessory
    let blocker = MacAppBlocker(runningApplications: { [app] })
    let profile = UUID()
    blocker.update(profileID: profile, sessionID: "one", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: profile, sessionID: "one", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 2)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testPickerErrorsDoNotClearQuitFailure() {
    let id = UUID()
    let model = MacAppSettingsModel.preview(
      profiles: [MacAppProfile(id: id, name: "Work")], selections: [:],
      lockedProfileID: id, isEnforcing: true)
    model.setState(isLocked: true, profileID: id, isEnforcing: true)
    model.setQuitFailure(true)
    model.clearError()
    XCTAssertNotNil(model.quitFailureMessage)
    model.addApplications(at: [], to: UUID())
    XCTAssertNotNil(model.errorMessage)
    XCTAssertNotNil(model.quitFailureMessage)
    model.clearError()
    XCTAssertNil(model.errorMessage)
    XCTAssertNotNil(model.quitFailureMessage)
    model.setState(isLocked: false, profileID: nil, isEnforcing: false)
    XCTAssertNil(model.quitFailureMessage)
    model.addApplications(at: [], to: UUID())
    XCTAssertNotNil(model.errorMessage)
    model.setState(isLocked: false, profileID: nil, isEnforcing: false)
    XCTAssertNotNil(model.errorMessage)
  }

  func testFailureRemainsUntilAllAffectedAppsExit() async {
    let first = FakeApp()
    let second = FakeApp()
    second.processIdentifier = 43
    var apps: [any MacRunningApplication] = [first, second]
    var changed: (() -> Void)?
    var states: [Bool] = []
    let failed = expectation(description: "both apps failed to exit")
    failed.expectedFulfillmentCount = 2
    let cleared = expectation(description: "failures cleared")
    let firstExitObserved = expectation(description: "first exit observed")
    var failureCount = 0
    let blocker = MacAppBlocker(
      runningApplications: {
        if apps.count == 1 { firstExitObserved.fulfill() }
        return apps
      },
      observeChanges: { callback in
        changed = callback
        return {}
      },
      sleep: {},
      onFailure: {
        failureCount += 1
        if failureCount <= 2 { failed.fulfill() }
      },
      onFailuresChanged: { state in
        states.append(state)
        if !state { cleared.fulfill() }
      })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await fulfillment(of: [failed], timeout: 1)
    XCTAssertEqual(states, [true])
    first.isTerminated = true
    apps = [second]
    changed?()
    await fulfillment(of: [firstExitObserved], timeout: 1)
    XCTAssertEqual(states, [true])
    second.isTerminated = true
    apps = []
    changed?()
    await fulfillment(of: [cleared], timeout: 1)
    XCTAssertEqual(states, [true, false])
  }

  func testSystemPathAndOwnProcessAreNeverTerminated() {
    let app = FakeApp()
    let selfBlocker = MacAppBlocker(runningApplications: { [app] }, currentApplication: app)
    selfBlocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 0)
    let blocker = MacAppBlocker(runningApplications: { [app] })
    app.applicationURL = URL(fileURLWithPath: "/System/Library/CoreServices/Other.app")
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 0)
    app.applicationURL = nil
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 0)
    app.applicationURL = URL(fileURLWithPath: "/Applications/Fixture.app")
    app.bundleIdentifier = "com.apple.finder"
    blocker.update(profileID: UUID(), sessionID: "finder", bundleIDs: ["com.apple.finder"])
    XCTAssertEqual(app.terminateCount, 0)
    XCTAssertEqual(app.metadataReads, 0)
    app.bundleIdentifier = "example.slack"
    blocker.update(profileID: UUID(), sessionID: "other", bundleIDs: ["example.other"])
    XCTAssertEqual(app.metadataReads, 0)
    app.isUserFacing = false
    app.activationPolicy = .prohibited
    blocker.update(profileID: UUID(), sessionID: "background", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 0)
    app.isUserFacing = true
    app.applicationURL = URL(fileURLWithPath: "/System/Applications/Example.app")
    blocker.update(profileID: UUID(), sessionID: "builtin", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    app.applicationURL = URL(
      fileURLWithPath: "/System/Library/CoreServices/Applications/Fixture-\(UUID()).app")
    blocker.update(profileID: UUID(), sessionID: "coreservices", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 2)
    app.activationPolicy = .accessory
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 2)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testCoreServicesApplicationsAreAllowedButServicesRemainProtected() {
    let applications = URL(
      fileURLWithPath: "/System/Library/CoreServices/Applications/DVD Player.app")
    let service = URL(fileURLWithPath: "/System/Library/CoreServices/Example.app")
    XCTAssertFalse(MacAppSettingsModel.isSystemService(applications))
    XCTAssertTrue(MacAppSettingsModel.isSystemService(service))
  }

  func testAddingDuringLockPersistsAndRemovalIsRefused() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let app = try makeBundle(in: root, name: "Fixture", identifier: "example.fixture")
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: id, name: "Work")
    XCTAssertEqual(
      MacAppSettingsModel(defaults: defaults).profiles, [MacAppProfile(id: id, name: "Work")])
    model.setState(isLocked: true, profileID: id, isEnforcing: false)
    model.removeApplication(bundleID: "example.slack", from: id)
    XCTAssertNotNil(model.errorMessage)
    model.addApplications(at: [app], to: id)
    XCTAssertEqual(model.selections[id]?.map(\.bundleID), ["example.fixture"])
    model.removeApplication(bundleID: "example.fixture", from: id)
    XCTAssertEqual(
      MacAppSettingsModel(defaults: defaults).selections[id]?.map(\.bundleID), ["example.fixture"])
    let home = UUID()
    model.observe(profileID: home, name: "Home")
    model.addApplications(at: [app], to: home)
    model.removeApplication(bundleID: "example.fixture", from: home)
    XCTAssertTrue(model.selections[home]?.isEmpty == true)
    model.setState(isLocked: true, profileID: nil, isEnforcing: false)
    XCTAssertTrue(model.isEditingLocked(for: home))
  }

  func testPickerNamesRejectedAppsAndKeepsValidSelections() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: id, name: "Work")
    var urls: [URL] = []
    for (name, identifier, background) in [
      ("Allowed", "example.allowed", false), ("Finder", "com.apple.finder", false),
      ("Agent", "example.agent", true),
    ] {
      let app = try makeBundle(
        in: root, name: name, identifier: identifier, flags: ["LSBackgroundOnly": background])
      urls.append(app)
    }
    let stringAgent = try makeBundle(
      in: root, name: "StringAgent", identifier: "example.stringagent",
      flags: ["LSBackgroundOnly": "1"])
    XCTAssertNil(MacAppSettingsModel.selectableBundle(at: stringAgent))
    urls.append(stringAgent)
    model.addApplications(at: urls, to: id)
    XCTAssertEqual(model.selections[id]?.map(\.bundleID), ["example.allowed"])
    let error = try XCTUnwrap(model.errorMessage)
    XCTAssertTrue(error.contains("Finder"))
    XCTAssertTrue(error.contains("Agent"))
    XCTAssertTrue(error.contains("StringAgent"))
    XCTAssertFalse(error.contains("Allowed"))
    XCTAssertFalse(error.contains(root.path))
    XCTAssertEqual(
      MacAppSettingsModel(defaults: defaults).selections[id]?.map(\.bundleID), ["example.allowed"])
    let menu = try makeBundle(
      in: root, name: "Menu", identifier: "example.menu", flags: ["LSUIElement": "1"])
    model.clearError()
    model.addApplications(at: [menu], to: id)
    XCTAssertNil(model.errorMessage)
    XCTAssertTrue(
      MacAppSettingsModel(defaults: defaults).selections[id]?.contains {
        $0.bundleID == "example.menu"
      } == true)
  }

  func testFutureSettingsVersionIsRefusedAndPreserved() throws {
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let data = Data(#"{"version":2,"profiles":[],"selections":[],"future":"keep"}"#.utf8)
    defaults.set(data, forKey: MacAppSettingsModel.storageKey)
    let model = MacAppSettingsModel(defaults: defaults)
    XCTAssertNotNil(model.errorMessage)
    model.observe(profileID: UUID(), name: "Work")
    model.addApplications(at: [], to: UUID())
    model.removeApplication(bundleID: "example.menu", from: UUID())
    XCTAssertEqual(defaults.data(forKey: MacAppSettingsModel.storageKey), data)
  }

  func testCorruptSettingsAreNotOverwritten() {
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let bad = Data("bad".utf8)
    defaults.set(bad, forKey: MacAppSettingsModel.storageKey)
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: UUID(), name: "Work")
    XCTAssertNotNil(model.errorMessage)
    XCTAssertEqual(defaults.data(forKey: MacAppSettingsModel.storageKey), bad)
  }
}
