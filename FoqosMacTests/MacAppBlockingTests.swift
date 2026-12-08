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

  func testAppPolicyIgnoresWebsiteRulesAndFollowsEffectiveState() {
    let profile = UUID()
    let now = Date(timeIntervalSince1970: 1_000)
    func record(
      _ state: ActiveProfileSyncRecord.State, mode: ActiveProfileSyncRecord.DomainMode,
      deadline: Date? = nil
    ) -> ActiveProfileSyncRecord {
      ActiveProfileSyncRecord(
        profileId: profile, profileName: "Work", sessionId: "fixture", domains: [],
        domainMode: mode, state: state, updatedAt: now,
        pauseEndsAt: state == .paused ? deadline : nil,
        breakEndsAt: state == .breakActive ? deadline : nil)
    }
    XCTAssertEqual(
      MacBlockingPolicy.effectiveState(for: record(.active, mode: .block), at: now), .active)
    XCTAssertEqual(
      MacBlockingPolicy.effectiveState(for: record(.active, mode: .allowOnly), at: now), .active)
    XCTAssertNil(MacBlockingPolicy.effectiveState(for: nil, at: now))
    for state in [ActiveProfileSyncRecord.State.paused, .breakActive, .inactive] {
      XCTAssertEqual(
        MacBlockingPolicy.effectiveState(for: record(state, mode: .block), at: now), state)
    }
    XCTAssertEqual(
      MacBlockingPolicy.effectiveState(for: record(.paused, mode: .block, deadline: now), at: now),
      .active)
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

  func testEnforcementAndCancellation() async {
    let app = FakeApp()
    var continuation: CheckedContinuation<Void, Error>?
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: { try await withCheckedThrowingContinuation { continuation = $0 } }
    )
    let profile = UUID()
    blocker.update(profileID: profile, sessionID: "one", bundleIDs: ["example.slack"])
    await Task.yield()
    XCTAssertEqual(app.terminateCount, 1)
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    continuation?.resume()
    await Task.yield()
    XCTAssertEqual(app.forceCount, 0)
  }

  func testDistinctWrappersForSameProcessAreDeduplicated() {
    let first = FakeApp()
    let second = FakeApp()
    second.identity = first.identity
    second.processIdentifier = 101
    let blocker = MacAppBlocker(runningApplications: { [first] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    blocker.consider(second)
    XCTAssertEqual(first.terminateCount, 1)
    XCTAssertEqual(second.terminateCount, 0)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testReusedPIDIsASeparateProcess() {
    let first = FakeApp()
    let replacement = FakeApp()
    let blocker = MacAppBlocker(runningApplications: { [first] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    blocker.consider(replacement)
    XCTAssertEqual(first.terminateCount, 1)
    XCTAssertEqual(replacement.terminateCount, 1)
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
    first.isTerminated = true
    blocker.consider(replacement)
    await fulfillment(of: [secondSleep], timeout: 1)
    continuations[0].resume()
    await Task.yield()
    blocker.consider(replacement)
    XCTAssertEqual(replacement.terminateCount, 1)
    XCTAssertEqual(first.forceCount, 0)
    XCTAssertEqual(replacement.forceCount, 0)
    replacement.isTerminated = true
    continuations[1].resume()
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testObservedMenuBarLaunchAndActivationAreDeduplicated() async {
    let app = FakeApp()
    app.activationPolicy = .accessory
    var apps: [any MacRunningApplication] = []
    var changed: (() -> Void)?
    var stopped = false
    var blocker: MacAppBlocker? = MacAppBlocker(
      runningApplications: { apps },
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
    await Task.yield()
    XCTAssertEqual(app.terminateCount, 1)
    let wrapper = FakeApp()
    wrapper.identity = app.identity
    blocker?.consider(wrapper)
    XCTAssertEqual(wrapper.terminateCount, 0)
    blocker?.update(profileID: nil, sessionID: nil, bundleIDs: [])
    changed?()
    await Task.yield()
    XCTAssertEqual(app.terminateCount, 1)
    blocker = nil
    await Task.yield()
    XCTAssertTrue(stopped)
  }

  func testRunningAppIsForceQuitAfterGracePeriod() async {
    let app = FakeApp()
    let forced = expectation(description: "force termination")
    app.onForce = {
      app.isTerminated = true
      forced.fulfill()
    }
    var continuation: CheckedContinuation<Void, Error>?
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: { try await withCheckedThrowingContinuation { continuation = $0 } }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await Task.yield()
    continuation?.resume()
    await fulfillment(of: [forced], timeout: 1)
    XCTAssertEqual(app.forceCount, 1)
  }

  func testAcceptedForceQuitIsVerifiedAndDeduplicated() async {
    let app = FakeApp()
    let firstSleep = expectation(description: "grace period")
    let secondSleep = expectation(description: "verification period")
    let failed = expectation(description: "failed to exit")
    var continuations: [CheckedContinuation<Void, Error>] = []
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: {
        try await withCheckedThrowingContinuation { continuation in
          continuations.append(continuation)
          if continuations.count == 1 { firstSleep.fulfill() } else { secondSleep.fulfill() }
        }
      }, onFailure: { failed.fulfill() }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await fulfillment(of: [firstSleep], timeout: 1)
    continuations[0].resume()
    await fulfillment(of: [secondSleep], timeout: 1)
    XCTAssertEqual(app.forceCount, 1)
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 1)
    continuations[1].resume()
    await fulfillment(of: [failed], timeout: 1)
  }

  func testCancellationDuringVerificationDoesNotReportFailure() async {
    let app = FakeApp()
    let firstSleep = expectation(description: "grace period")
    let secondSleep = expectation(description: "verification period")
    let failed = expectation(description: "no stale failure")
    failed.isInverted = true
    var continuations: [CheckedContinuation<Void, Error>] = []
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: {
        try await withCheckedThrowingContinuation { continuation in
          continuations.append(continuation)
          if continuations.count == 1 { firstSleep.fulfill() } else { secondSleep.fulfill() }
        }
      }, onFailure: { failed.fulfill() }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await fulfillment(of: [firstSleep], timeout: 1)
    continuations[0].resume()
    await fulfillment(of: [secondSleep], timeout: 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    continuations[1].resume()
    await fulfillment(of: [failed], timeout: 0.1)
  }

  func testExitDuringVerificationDoesNotReportFailure() async {
    let app = FakeApp()
    let firstSleep = expectation(description: "grace period")
    let secondSleep = expectation(description: "verification period")
    let failed = expectation(description: "no failure after exit")
    failed.isInverted = true
    var continuations: [CheckedContinuation<Void, Error>] = []
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: {
        try await withCheckedThrowingContinuation { continuation in
          continuations.append(continuation)
          if continuations.count == 1 { firstSleep.fulfill() } else { secondSleep.fulfill() }
        }
      }, onFailure: { failed.fulfill() }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await fulfillment(of: [firstSleep], timeout: 1)
    continuations[0].resume()
    await fulfillment(of: [secondSleep], timeout: 1)
    app.isTerminated = true
    continuations[1].resume()
    await fulfillment(of: [failed], timeout: 0.1)
  }

  func testOnlyLockedProfilePreventsRemoval() {
    let work = MacAppProfile(id: UUID(), name: "Work")
    let home = MacAppProfile(id: UUID(), name: "Home")
    let app = MacAppSelection(bundleID: "example.app", name: "App")
    let model = MacAppSettingsModel.preview(
      profiles: [work, home], selections: [work.id: [app], home.id: [app]],
      lockedProfileID: work.id, isEnforcing: true)
    model.removeApplication(bundleID: app.bundleID, from: home.id)
    XCTAssertTrue(model.selections[home.id]?.isEmpty == true)
    model.removeApplication(bundleID: app.bundleID, from: work.id)
    XCTAssertEqual(model.selections[work.id], [app])
    model.setState(isLocked: true, profileID: nil, isEnforcing: false)
    XCTAssertTrue(model.isEditingLocked(for: home.id))
  }

  func testFailureClearsWhenSessionEndsButOtherErrorsRemain() {
    let id = UUID()
    let model = MacAppSettingsModel.preview(
      profiles: [MacAppProfile(id: id, name: "Work")], selections: [:],
      lockedProfileID: id, isEnforcing: true)
    model.setState(isLocked: true, profileID: id, isEnforcing: true, sessionID: "one")
    model.setQuitFailure(true)
    model.setState(isLocked: false, profileID: nil, isEnforcing: false)
    XCTAssertNil(model.quitFailureMessage)
    model.addApplications(at: [], to: UUID())
    XCTAssertNotNil(model.errorMessage)
    model.setState(isLocked: false, profileID: nil, isEnforcing: false)
    XCTAssertNotNil(model.errorMessage)
  }

  func testPickerErrorsDoNotClearQuitFailure() {
    let id = UUID()
    let model = MacAppSettingsModel.preview(
      profiles: [MacAppProfile(id: id, name: "Work")], selections: [:],
      lockedProfileID: id, isEnforcing: true)
    model.setState(isLocked: true, profileID: id, isEnforcing: true, sessionID: "one")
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
  }

  func testFailureRemainsUntilAllAffectedAppsExit() async {
    let first = FakeApp()
    let second = FakeApp()
    var apps: [any MacRunningApplication] = [first, second]
    var changed: (() -> Void)?
    var states: [Bool] = []
    let failed = expectation(description: "both apps failed to exit")
    failed.expectedFulfillmentCount = 2
    let cleared = expectation(description: "failures cleared")
    var failureCount = 0
    let blocker = MacAppBlocker(
      runningApplications: { apps },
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
    await Task.yield()
    XCTAssertEqual(states, [true])
    second.isTerminated = true
    apps = []
    changed?()
    await fulfillment(of: [cleared], timeout: 1)
    XCTAssertEqual(states, [true, false])
  }

  func testGracefulExitDoesNotForceQuit() async {
    let app = FakeApp()
    var continuation: CheckedContinuation<Void, Error>?
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: { try await withCheckedThrowingContinuation { continuation = $0 } }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await Task.yield()
    app.isTerminated = true
    continuation?.resume()
    await Task.yield()
    XCTAssertEqual(app.forceCount, 0)
  }

  func testPolicyIsRecheckedBeforeEscalation() async {
    let app = FakeApp()
    var isCurrent = true
    var continuation: CheckedContinuation<Void, Error>?
    let blocker = MacAppBlocker(
      runningApplications: { [app] },
      sleep: { try await withCheckedThrowingContinuation { continuation = $0 } },
      isCurrent: { isCurrent }
    )
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    await Task.yield()
    isCurrent = false
    continuation?.resume()
    await Task.yield()
    XCTAssertEqual(app.forceCount, 0)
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
  }

  func testRegularBuiltInAppCanBeBlocked() {
    let app = FakeApp()
    app.applicationURL = URL(fileURLWithPath: "/System/Applications/Example.app")
    let blocker = MacAppBlocker(runningApplications: { [app] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testCoreServicesApplicationsAreAllowedButServicesRemainProtected() {
    let applications = URL(
      fileURLWithPath: "/System/Library/CoreServices/Applications/DVD Player.app")
    let service = URL(fileURLWithPath: "/System/Library/CoreServices/Example.app")
    XCTAssertFalse(MacAppSettingsModel.isSystemService(applications))
    XCTAssertTrue(MacAppSettingsModel.isSystemService(service))
    let app = FakeApp()
    app.applicationURL = applications.deletingLastPathComponent()
      .appendingPathComponent("Fixture-\(UUID().uuidString).app")
    let blocker = MacAppBlocker(runningApplications: { [app] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    app.bundleIdentifier = "com.apple.finder"
    blocker.update(profileID: UUID(), sessionID: "two", bundleIDs: ["com.apple.finder"])
    XCTAssertEqual(app.terminateCount, 1)
  }

  func testInitiallyProhibitedSelectedAppIsEnforcedButBackgroundAppsAreNot() {
    let app = FakeApp()
    let blocker = MacAppBlocker(runningApplications: { [app] })
    app.bundleIdentifier = "com.apple.finder"
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["com.apple.finder"])
    XCTAssertEqual(app.terminateCount, 0)
    XCTAssertEqual(app.metadataReads, 0)
    app.bundleIdentifier = "example.slack"
    app.isUserFacing = false
    app.activationPolicy = .prohibited
    blocker.update(profileID: UUID(), sessionID: "two", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 0)
    app.isUserFacing = true
    blocker.update(profileID: UUID(), sessionID: "three", bundleIDs: ["example.slack"])
    XCTAssertEqual(app.terminateCount, 1)
    app.activationPolicy = .accessory
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
  }

  func testUnselectedAppDoesNotReadBundleMetadata() {
    let app = FakeApp()
    let blocker = MacAppBlocker(runningApplications: { [app] })
    blocker.update(profileID: UUID(), sessionID: "one", bundleIDs: ["example.other"])
    XCTAssertEqual(app.metadataReads, 0)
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
    model.setState(isLocked: true, profileID: id, isEnforcing: false)
    model.addApplications(at: [app], to: id)
    XCTAssertEqual(model.selections[id]?.map(\.bundleID), ["example.fixture"])
    model.removeApplication(bundleID: "example.fixture", from: id)
    XCTAssertEqual(
      MacAppSettingsModel(defaults: defaults).selections[id]?.map(\.bundleID), ["example.fixture"])
  }

  func testPickerRejectsProtectedAndBackgroundApplications() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: id, name: "Work")
    for (name, identifier, background) in [
      ("Finder", "com.apple.finder", false), ("Agent", "example.agent", true),
    ] {
      let app = try makeBundle(
        in: root, name: name, identifier: identifier,
        flags: ["LSBackgroundOnly": background ? "1" : "0"])
      if background { XCTAssertNil(MacAppSettingsModel.selectableBundle(at: app)) }
      model.addApplications(at: [app], to: id)
      XCTAssertNotNil(model.errorMessage)
      model.clearError()
    }
    XCTAssertTrue((model.selections[id] ?? []).isEmpty)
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
    model.addApplications(at: urls, to: id)
    XCTAssertEqual(model.selections[id]?.map(\.bundleID), ["example.allowed"])
    let error = try XCTUnwrap(model.errorMessage)
    XCTAssertTrue(error.contains("Finder"))
    XCTAssertTrue(error.contains("Agent"))
    XCTAssertFalse(error.contains("Allowed"))
    XCTAssertFalse(error.contains(root.path))
    XCTAssertEqual(
      MacAppSettingsModel(defaults: defaults).selections[id]?.map(\.bundleID), ["example.allowed"])
  }

  func testMenuBarAppCanBeSelectedAndEnforcedAfterPause() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let appURL = try makeBundle(
      in: root, name: "Menu", identifier: "example.menu", flags: ["LSUIElement": "1"])
    let suite = "foqos-test-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let model = MacAppSettingsModel(defaults: defaults)
    model.observe(profileID: id, name: "Work")
    model.addApplications(at: [appURL], to: id)
    XCTAssertNil(model.errorMessage)
    let restored = MacAppSettingsModel(defaults: defaults)
    XCTAssertEqual(restored.selections[id]?.map(\.bundleID), ["example.menu"])

    let app = FakeApp()
    app.bundleIdentifier = "example.menu"
    app.activationPolicy = .accessory
    app.applicationURL = appURL
    let blocker = MacAppBlocker(runningApplications: { [app] })
    blocker.update(profileID: id, sessionID: "one", bundleIDs: ["example.menu"])
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
    blocker.consider(app)
    XCTAssertEqual(app.terminateCount, 1)
    blocker.update(profileID: id, sessionID: "one", bundleIDs: ["example.menu"])
    XCTAssertEqual(app.terminateCount, 2)
    blocker.update(profileID: nil, sessionID: nil, bundleIDs: [])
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

  func testProfilePersistenceAndLockedRemoval() {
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
  }
}
