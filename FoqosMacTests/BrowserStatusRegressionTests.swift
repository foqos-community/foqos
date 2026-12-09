import Combine
import Foundation
import XCTest

final class BrowserStatusRegressionTests: XCTestCase {
  @MainActor
  func testSuccessfulAllowSurvivesOlderRefresh() async {
    let browser = SupportedBrowser.all[0]
    let silentStarted = expectation(description: "silent permission request started")
    let silentProcessed = expectation(description: "stale permission result processed")
    var refreshCompletions = 0
    let consentGranted = expectation(description: "explicit consent result applied")
    let releaseSilent = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var blockSilent = false
    let blocker = BrowserTabBlocker(
      isInstalled: { $0 == browser.id },
      running: { _ in BrowserProcess(processIdentifier: 99999, launchDate: nil) },
      permission: { _, prompt in
        if prompt { return .connected }
        if lock.withLock({ blockSilent }) {
          silentStarted.fulfill()
          _ = releaseSilent.wait(timeout: .now() + 5)
        }
        return .notDetermined
      },
      refreshCompleted: {
        refreshCompletions += 1
        if refreshCompletions == 2 { silentProcessed.fulfill() }
      }
    )
    defer { releaseSilent.signal() }
    var subscriptions = Set<AnyCancellable>()
    let initial = expectation(description: "initial status applied")
    blocker.$access.filter { $0[browser.id] == .notDetermined }.first().sink { _ in
      initial.fulfill()
    }.store(in: &subscriptions)
    await fulfillment(of: [initial], timeout: 5)
    lock.withLock { blockSilent = true }
    blocker.refresh()
    await fulfillment(of: [silentStarted], timeout: 5)
    blocker.$access.filter { $0[browser.id] == .connected }.first().sink { _ in
      consentGranted.fulfill()
    }.store(in: &subscriptions)
    blocker.requestAccess(browser)
    await fulfillment(of: [consentGranted], timeout: 5)
    releaseSilent.signal()
    await fulfillment(of: [silentProcessed], timeout: 5)
    XCTAssertEqual(blocker.access[browser.id], .connected)
  }

  @MainActor
  func testScanPublishesNotRunningWhileInitialRefreshIsPending() async {
    let browser = SupportedBrowser.all[0]
    let silentStarted = expectation(description: "initial silent permission request started")
    let staleProcessed = expectation(description: "initial stale result processed")
    let releaseSilent = DispatchSemaphore(value: 0)
    defer { releaseSilent.signal() }
    var isRunning = true
    let blocker = BrowserTabBlocker(
      isInstalled: { $0 == browser.id },
      running: { id in
        id == browser.id && isRunning
          ? BrowserProcess(processIdentifier: 99999, launchDate: nil) : nil
      },
      permission: { _, _ in
        silentStarted.fulfill()
        _ = releaseSilent.wait(timeout: .now() + 5)
        return .notDetermined
      },
      refreshCompleted: { staleProcessed.fulfill() }
    )
    await fulfillment(of: [silentStarted], timeout: 5)
    XCTAssertNil(blocker.access[browser.id])
    isRunning = false
    blocker.update(rules: FilterRules(isEnabled: true, domains: ["reddit.com"]))
    XCTAssertEqual(blocker.access[browser.id], .notRunning)
    blocker.update(rules: .disabled)
    releaseSilent.signal()
    await fulfillment(of: [staleProcessed], timeout: 5)
    XCTAssertEqual(blocker.access[browser.id], .notRunning)
  }

  @MainActor
  func testActiveRefreshPreservesEnforcementFailure() async {
    let browser = SupportedBrowser.all[0]
    let newlyInstalled = SupportedBrowser.all[1]
    guard Bundle.main.url(forResource: "Blocked", withExtension: "html") == nil else {
      XCTFail("Fixture requires a hostless test bundle without Blocked.html")
      return
    }
    var showSecondBrowser = false
    var runningLookups = 0
    let initial = expectation(description: "initial permission result")
    let blocker = BrowserTabBlocker(
      isInstalled: { $0 == browser.id || (showSecondBrowser && $0 == newlyInstalled.id) },
      running: { id in
        runningLookups += 1
        return id == browser.id ? BrowserProcess(processIdentifier: 99999, launchDate: nil) : nil
      },
      permission: { _, _ in .connected }
    )
    var subscriptions = Set<AnyCancellable>()
    blocker.$access.filter { $0[browser.id] == .connected }.first().sink { _ in
      initial.fulfill()
    }.store(in: &subscriptions)
    await fulfillment(of: [initial], timeout: 5)
    blocker.update(rules: FilterRules(isEnabled: true, domains: ["reddit.com"]))
    XCTAssertEqual(blocker.access[browser.id], .failed(-43))
    let lookupsAfterScan = runningLookups
    showSecondBrowser = true
    blocker.refresh()
    XCTAssertEqual(blocker.installed.map(\.id), [browser.id, newlyInstalled.id])
    XCTAssertEqual(runningLookups, lookupsAfterScan)
    XCTAssertEqual(blocker.access[browser.id], .failed(-43))
    blocker.update(rules: .disabled)
    let refreshed = expectation(description: "disabled policy refresh applied")
    blocker.$access.filter { $0[browser.id] == .connected }.first().sink { _ in
      refreshed.fulfill()
    }.store(in: &subscriptions)
    blocker.refresh()
    await fulfillment(of: [refreshed], timeout: 5)
  }

}
