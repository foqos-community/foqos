import Carbon
import Foundation
import XCTest

final class BrowserTabPolicyTests: XCTestCase {
  private let page = URL(fileURLWithPath: "/fixture/Blocked.html")
  private let browser = SupportedBrowser.all[0]

  func testHostMatchingAndDisabledRules() {
    let policy = BrowserTabPolicy()
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com", "xn--bcher-kva.example"]))
    XCTAssertEqual(policy.blockedHost(in: "https://old.reddit.com/r/x"), "old.reddit.com")
    for address in ["https://xn--bcher-kva.example/path", "https://bücher.example/path"] {
      XCTAssertEqual(policy.blockedHost(in: address), "xn--bcher-kva.example")
    }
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
    policy.update(FilterRules(isEnabled: true, domains: ["reddit.com", "xn--bcher-kva.example"]))
    let fixture = FixtureTransport()
    fixture.addresses = [
      1: ["https://reddit.com/a", "https://reddit.com/a"],
      2: ["https://reddit.com/a", "https://reddit.com/b"],
      3: ["https://reddit.com/a", "https://reddit.com/a"],
      4: ["https://xn--bcher-kva.example/path", "https://xn--bcher-kva.example/path"],
      5: ["https://bücher.example/path", "https://bücher.example/path"],
    ]
    fixture.onPrepare = { tab in
      if tab == 3 { fixture.addresses[3] = ["https://reddit.com/b"] }
    }
    try sweep(browser: browser, transport: fixture, policy: policy, page: page)
    XCTAssertEqual(fixture.writes.map(\.tab), [1, 4, 5])
    XCTAssertEqual(
      fixture.writes.map(\.address),
      ["reddit.com", "xn--bcher-kva.example", "xn--bcher-kva.example"].map {
        "\(page.absoluteString)#\($0)"
      })
  }

  func testPolicyChangeDuringPreflightPreventsWrite() throws {
    for scenario in ["changedOnRead", "changedOnPrepare", "disabledOnPrepare"] {
      let policy = BrowserTabPolicy()
      policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
      let fixture = FixtureTransport()
      fixture.addresses = [1: ["https://reddit.com", "https://reddit.com"]]
      fixture.onPrepare = { _ in
        if scenario == "changedOnPrepare" {
          policy.update(FilterRules(isEnabled: true, domains: ["other.example"]))
        } else if scenario == "disabledOnPrepare" {
          policy.update(.disabled)
        }
      }
      var reads = 0
      fixture.onRead = { _ in
        reads += 1
        if scenario == "changedOnRead" && reads == 2 {
          policy.update(FilterRules(isEnabled: true, domains: ["other.example"]))
        }
      }
      try sweep(browser: browser, transport: fixture, policy: policy, page: page)
      XCTAssertTrue(fixture.writes.isEmpty, scenario)
    }
  }

  func testRecoverableTabFailureDoesNotSkipLaterTab() throws {
    for code in [-1712, -1728] {
      let policy = BrowserTabPolicy()
      policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
      let fixture = FixtureTransport()
      fixture.failures = [1: code]
      fixture.addresses = [
        2: ["https://reddit.com", "https://reddit.com"],
        4: ["https://reddit.com", "https://reddit.com"],
      ]
      if code == -1728 {
        try sweep(browser: browser, transport: fixture, policy: policy, page: page)
      } else {
        XCTAssertThrowsError(
          try sweep(browser: browser, transport: fixture, policy: policy, page: page)
        ) {
          XCTAssertEqual(($0 as NSError).code, code)
        }
      }
      XCTAssertEqual(fixture.writes.map(\.tab), [2, 4])
    }
  }

  func testSilentBrowserStopsAfterProbeAndSkipsProbeWhenDisabled() {
    for disableOnTimeout in [false, true] {
      let policy = BrowserTabPolicy()
      policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
      let fixture = FixtureTransport()
      fixture.silenceAfterFirstRead = true
      fixture.onTimeout = {
        if disableOnTimeout { policy.update(.disabled) }
      }
      XCTAssertThrowsError(
        try sweep(browser: browser, transport: fixture, policy: policy, page: page)
      ) {
        XCTAssertEqual(($0 as NSError).code, -1712)
      }
      XCTAssertEqual(fixture.windowCalls, disableOnTimeout ? 1 : 2)
      XCTAssertEqual(fixture.tabWindows, [0])
      XCTAssertEqual(fixture.readTabs, [1])
      XCTAssertTrue(fixture.writes.isEmpty)
    }
  }

  func testBackgroundEventsDoNotPromptForConsent() throws {
    var observed: [NSAppleEventDescriptor.SendOptions] = []
    let transport = AppleEventTransport(pid: 0, launchDate: nil) { _, options, _ in
      observed.append(options)
      return .null()
    }
    try transport.setAddress("file:///fixture/Blocked.html", browser: browser, tab: .null())
    let options = try XCTUnwrap(observed.first)
    XCTAssertNotEqual(options.rawValue & UInt(kAEDoNotPromptForUserConsent), 0)
    XCTAssertTrue(options.contains(.neverInteract))
    XCTAssertTrue(options.contains(.waitForReply))
  }

  func testConsentRequiredStopsSweep() {
    for code in [Int(errAEEventWouldRequireUserConsent), -1743] {
      let policy = BrowserTabPolicy()
      policy.update(FilterRules(isEnabled: true, domains: ["reddit.com"]))
      let fixture = FixtureTransport()
      fixture.failures = [1: code]
      fixture.addresses = [2: ["https://reddit.com", "https://reddit.com"]]
      XCTAssertThrowsError(
        try sweep(browser: browser, transport: fixture, policy: policy, page: page)
      ) {
        XCTAssertEqual(($0 as NSError).code, code)
      }
      XCTAssertTrue(fixture.writes.isEmpty)
    }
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
  var onPrepare: ((Int) -> Void)?
  var currentTab = 0
  var onRead: ((Int) -> Void)?
  var silenceAfterFirstRead = false
  var silent = false
  var onTimeout: (() -> Void)?
  var windowCalls = 0
  var tabWindows: [Int] = []
  var readTabs: [Int] = []
  func windows(_ browser: SupportedBrowser) throws -> [Int] {
    windowCalls += 1
    if silent { throw NSError(domain: NSOSStatusErrorDomain, code: -1712) }
    return [0, 1]
  }
  func tabs(_ browser: SupportedBrowser, window: Int) throws -> [Int] {
    tabWindows.append(window)
    if silent { throw NSError(domain: NSOSStatusErrorDomain, code: -1712) }
    return window == 0 ? [1, 2, 3] : [4, 5]
  }
  func address(_ browser: SupportedBrowser, tab: Int) throws -> String? {
    readTabs.append(tab)
    if silenceAfterFirstRead {
      silent = true
      onTimeout?()
    }
    if silent { throw NSError(domain: NSOSStatusErrorDomain, code: -1712) }
    currentTab = tab
    onRead?(tab)
    if let code = failures[tab] { throw NSError(domain: NSOSStatusErrorDomain, code: code) }
    guard var values = addresses[tab], !values.isEmpty else {
      throw NSError(domain: NSOSStatusErrorDomain, code: -1728)
    }
    let value = values.removeFirst()
    addresses[tab] = values
    return value
  }
  func prepareWrite(_ browser: SupportedBrowser) throws { onPrepare?(currentTab) }
  func setAddress(_ address: String, browser: SupportedBrowser, tab: Int) throws {
    writes.append((tab: tab, address: address))
  }
}
