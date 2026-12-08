import Darwin
import XCTest

final class WebFlowDecisionTests: XCTestCase {
  private let rules = FilterRules(isEnabled: true, domains: ["blocked.example"])

  func testGivenUnlistedSocketHostname_WhenConnectingOverHTTPS_ThenInspectsTLS() {
    XCTAssertEqual(decision("cdn.example", port: "443", protocol: IPPROTO_TCP), .inspectData)
  }

  func testGivenBlockedHostname_WhenConnectingOverHTTPS_ThenDropsImmediately() {
    XCTAssertEqual(decision("www.blocked.example", port: "443", protocol: IPPROTO_TCP), .drop)
  }

  func testGivenMissingHostname_WhenConnectingOverHTTPS_ThenInspectsTLS() {
    XCTAssertEqual(decision(nil, port: "443", protocol: IPPROTO_TCP), .inspectData)
  }

  func testUDPWebPortsUseSocketHostname() {
    for port in ["443", "8443"] {
      XCTAssertEqual(decision("www.blocked.example", port: port, protocol: IPPROTO_UDP), .drop)
      XCTAssertEqual(decision("cdn.example", port: port, protocol: IPPROTO_UDP), .allow)
      XCTAssertEqual(decision(nil, port: port, protocol: IPPROTO_UDP), .drop)
      let paused = FilterRules(isEnabled: false, domains: ["blocked.example"])
      XCTAssertEqual(
        WebFlowDecision.evaluate(
          hostname: nil, port: port, socketProtocol: IPPROTO_UDP, rules: paused), .allow)
    }
  }

  func testHTTPUsesSocketHostname() {
    XCTAssertEqual(decision("www.blocked.example", port: "80", protocol: IPPROTO_TCP), .drop)
    XCTAssertEqual(decision("cdn.example", port: "80", protocol: IPPROTO_TCP), .inspectData)
    XCTAssertEqual(decision(nil, port: "80", protocol: IPPROTO_TCP), .inspectData)
  }

  func testAlternatePortsAndUnrelatedTraffic() {
    for port in ["80", "443", "8080", "8443"] {
      XCTAssertEqual(decision("cdn.example", port: port, protocol: IPPROTO_TCP), .inspectData)
      XCTAssertEqual(decision("blocked.example", port: port, protocol: IPPROTO_TCP), .drop)
      if port == "80" || port == "8080" {
        XCTAssertEqual(decision(nil, port: port, protocol: IPPROTO_UDP), .allow)
      }
    }
    XCTAssertEqual(decision("cdn.example", port: "1234", protocol: IPPROTO_TCP), .allow)
    XCTAssertEqual(decision("blocked.example", port: "1234", protocol: IPPROTO_TCP), .allow)
    XCTAssertEqual(decision("blocked.example", port: "1234", protocol: IPPROTO_UDP), .allow)
  }

  func testGivenDisabledRules_WhenEvaluatingFlows_ThenOnlySecureTCPIsInspected() {
    let paused = FilterRules(isEnabled: false, domains: ["blocked.example"])
    for hostname in ["blocked.example", "allowed.example", nil] as [String?] {
      for port in ["443", "8443"] {
        XCTAssertEqual(
          WebFlowDecision.evaluate(
            hostname: hostname, port: port, socketProtocol: IPPROTO_TCP, rules: paused),
          .inspectData)
      }
      XCTAssertEqual(
        WebFlowDecision.evaluate(
          hostname: hostname, port: "443", socketProtocol: IPPROTO_UDP, rules: paused),
        .allow)
      XCTAssertEqual(
        WebFlowDecision.evaluate(
          hostname: hostname, port: "80", socketProtocol: IPPROTO_TCP, rules: paused),
        .allow)
    }
    for port in ["80", "8080"] {
      for socketProtocol in [IPPROTO_TCP, IPPROTO_UDP] {
        XCTAssertEqual(
          WebFlowDecision.evaluate(
            hostname: "blocked.example", port: port, socketProtocol: socketProtocol, rules: paused),
          .allow)
      }
    }
    XCTAssertFalse(WebFlowDecision.shouldBlock("blocked.example", rules: paused))
    XCTAssertTrue(WebFlowDecision.shouldBlock("blocked.example", rules: rules))
    XCTAssertFalse(WebFlowDecision.shouldBlock("allowed.example", rules: rules))
  }

  private func decision(_ hostname: String?, port: String, protocol socketProtocol: Int32)
    -> WebFlowDecision
  {
    WebFlowDecision.evaluate(
      hostname: hostname, port: port, socketProtocol: socketProtocol, rules: rules)
  }
}
