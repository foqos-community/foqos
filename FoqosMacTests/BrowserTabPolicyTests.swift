import Carbon
import Foundation
import XCTest

final class BrowserTabPolicyTests: XCTestCase {
  private let page = URL(fileURLWithPath: "/fixture/Blocked.html")
  private let browser = SupportedBrowser.all[0]

  func testHostMatchingAndDisabledRules() {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    XCTAssertEqual(policy.blockedHost(in: "https://old.reddit.com/r/x"), "old.reddit.com")
    for address in [
      "https://notreddit.com", "file:///Blocked.html#reddit.com", "about:blank", "https://",
      "http://example.com",
    ] {
      XCTAssertNil(policy.blockedHost(in: address))
    }
    policy.update(.disabled)
    XCTAssertNil(policy.blockedHost(in: "https://reddit.com"))
  }

  func testSweepRechecksNavigationAndPolicy() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.addresses = [
      1: ["https://reddit.com/a", "https://reddit.com/a"],
      2: ["https://reddit.com/a", "https://example.com"], 3: ["https://reddit.com/a"],
    ]
    fixture.onRead = { tab in if tab == 3 { policy.update(.disabled) } }
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertEqual(fixture.writes.count, 1)
    let write = try XCTUnwrap(fixture.writes.first)
    XCTAssertEqual(write.tab, 1)
    XCTAssertEqual(URLComponents(string: write.address)?.fragment, "reddit.com")
  }

  func testVanishedTabDoesNotStopLaterWindow() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.addresses = [2: ["https://reddit.com", "https://reddit.com"]]
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertEqual(fixture.writes.count, 1)
  }

  func testChangedRulesPreventPendingWrite() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.addresses = [1: ["https://reddit.com", "https://reddit.com"]]
    var reads = 0
    fixture.onRead = { _ in
      reads += 1
      if reads == 2 { policy.update(FilterRules(isEnabled: true, domains: ["other.example"])) }
    }
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertTrue(fixture.writes.isEmpty)
  }

  func testRecoverableTabFailureDoesNotSkipLaterTab() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.failures = [1: -1712]
    fixture.addresses = [2: ["https://reddit.com", "https://reddit.com"]]
    XCTAssertThrowsError(
      try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    ) {
      XCTAssertEqual(($0 as NSError).code, -1712)
    }
    XCTAssertEqual(fixture.writes.map(\.tab), [2])
  }

  func testBackgroundEventsDoNotPromptForConsent() {
    XCTAssertNotEqual(
      browserBackgroundSendOptions.rawValue & UInt(kAEDoNotPromptForUserConsent), 0)
    XCTAssertTrue(browserBackgroundSendOptions.contains(.neverInteract))
  }

  func testConsentRequiredStopsSweep() {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.failures = [1: Int(errAEEventWouldRequireUserConsent)]
    fixture.addresses = [2: ["https://reddit.com", "https://reddit.com"]]
    XCTAssertThrowsError(
      try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    ) {
      XCTAssertEqual(($0 as NSError).code, Int(errAEEventWouldRequireUserConsent))
    }
    XCTAssertTrue(fixture.writes.isEmpty)
  }

  func testLostPermissionStopsSweep() {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.failures = [1: -1743]
    fixture.addresses = [2: ["https://reddit.com", "https://reddit.com"]]
    XCTAssertThrowsError(
      try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    ) {
      XCTAssertEqual(($0 as NSError).code, -1743)
    }
    XCTAssertTrue(fixture.writes.isEmpty)
  }

  func testPolicyChangeDuringPreflightPreventsWrite() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.addresses = [1: ["https://reddit.com", "https://reddit.com"]]
    fixture.onPrepare = { policy.update(.disabled) }
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertTrue(fixture.writes.isEmpty)
  }

  func testIDNAHostsMatchFilterAndRedirectUsingWireHost() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["xn--bcher-kva.example"]))
    for address in ["https://xn--bcher-kva.example/path", "https://bücher.example/path"] {
      XCTAssertEqual(policy.blockedHost(in: address), "xn--bcher-kva.example")
      let fixture = FixtureTransport()
      fixture.addresses = [1: [address, address]]
      try sweep(browser: browser, transport: fixture, policy: policy, page: page)
      let write = try XCTUnwrap(fixture.writes.first)
      XCTAssertEqual(URLComponents(string: write.address)?.fragment, "xn--bcher-kva.example")
    }
  }

  func testNavigationDuringPreflightDoesNotRedirect() throws {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
    let fixture = FixtureTransport()
    fixture.addresses = [1: ["https://reddit.com", "https://reddit.com"]]
    fixture.onPrepare = { fixture.addresses[1] = ["https://example.com"] }
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertTrue(fixture.writes.isEmpty)
  }

  func testBrowserTableMatchesSandboxEntitlements() throws {
    let expected: Set<String> = [
      "com.apple.Safari", "com.google.Chrome", "company.thebrowser.dia",
      "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
      "com.operasoftware.Opera", "net.imput.helium",
    ]
    XCTAssertEqual(Set(SupportedBrowser.all.map(\.id)), expected)
    let codes = Dictionary(
      uniqueKeysWithValues: SupportedBrowser.all.map {
        ($0.id, "\($0.windowClass)/\($0.tabClass)/\($0.urlProperty)")
      })
    XCTAssertEqual(codes["com.apple.Safari"], "cwin/bTab/pURL")
    XCTAssertEqual(codes["company.thebrowser.Browser"], "WiND/tAbB/URL ")
    XCTAssertEqual(codes["company.thebrowser.dia"], "cwin/DiaT/URL ")
    for id in expected.subtracting([
      "com.apple.Safari", "company.thebrowser.Browser", "company.thebrowser.dia",
    ]) {
      XCTAssertEqual(codes[id], "cwin/CrTb/URL ")
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
    for name in ["FoqosMac.entitlements", "FoqosMac.Debug.entitlements"] {
      let data = try Data(contentsOf: root.appendingPathComponent("FoqosMac/\(name)"))
      let plist = try XCTUnwrap(
        PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
      XCTAssertEqual(plist["com.apple.security.app-sandbox"] as? Bool, true)
      XCTAssertEqual(plist["com.apple.security.automation.apple-events"] as? Bool, true)
      XCTAssertEqual(
        Set(
          try XCTUnwrap(plist["com.apple.security.temporary-exception.apple-events"] as? [String])),
        expected)
    }
  }
}

private final class FixtureTransport: BrowserTransport {
  var addresses: [Int: [String]] = [:]
  var writes: [(tab: Int, address: String)] = []
  var failures: [Int: Int] = [:]
  var onPrepare: (() -> Void)?
  var onRead: ((Int) -> Void)?
  func windows(_ browser: SupportedBrowser) throws -> [Int] { [0, 1] }
  func tabs(_ browser: SupportedBrowser, window: Int) throws -> [Int] {
    window == 0 ? [1] : [2, 3]
  }
  func address(_ browser: SupportedBrowser, tab: Int) throws -> String? {
    onRead?(tab)
    if let code = failures[tab] { throw NSError(domain: NSOSStatusErrorDomain, code: code) }
    guard var values = addresses[tab], !values.isEmpty else {
      throw NSError(domain: NSOSStatusErrorDomain, code: -1728)
    }
    let value = values.removeFirst()
    addresses[tab] = values
    return value
  }
  func prepareWrite(_ browser: SupportedBrowser) throws { onPrepare?() }
  func setAddress(_ address: String, browser: SupportedBrowser, tab: Int) throws {
    writes.append((tab: tab, address: address))
  }
}
