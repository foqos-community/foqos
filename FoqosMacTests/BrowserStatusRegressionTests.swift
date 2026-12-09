import Combine
import Foundation
import XCTest

final class BrowserStatusRegressionTests: XCTestCase {
  @MainActor
  func testSuccessfulAllowSurvivesOlderRefresh() async {
    let browser = SupportedBrowser.all[0]
    let silentStarted = expectation(description: "silent permission request started")
    let silentReleased = expectation(description: "silent permission request returned")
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
          silentReleased.fulfill()
        }
        return .notDetermined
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
    await fulfillment(of: [silentReleased], timeout: 5)
    try? await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(blocker.access[browser.id], .connected)
  }

  @MainActor
  func testScanPublishesNotRunningWhileInitialRefreshIsPending() async {
    let browser = SupportedBrowser.all[0]
    let silentStarted = expectation(description: "initial silent permission request started")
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
      }
    )
    await fulfillment(of: [silentStarted], timeout: 5)
    XCTAssertNil(blocker.access[browser.id])
    isRunning = false
    blocker.update(rules: FilterRules(isEnabled: true, domains: ["reddit.com"]))
    XCTAssertEqual(blocker.access[browser.id], .notRunning)
  }

}
