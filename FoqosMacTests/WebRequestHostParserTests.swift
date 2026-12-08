import Foundation
import XCTest

final class WebRequestHostParserTests: XCTestCase {
  func testOriginFormHostAndRules() {
    let rules = FilterRules(isEnabled: true, domains: ["blocked.example"])
    for request in [
      "GET /path HTTP/1.1\r\nhOsT: WWW.Blocked.Example:8080\r\n\r\n",
      "GET / HTTP/1.0\r\nHost: www.blocked.example\r\n\r\n",
    ] {
      guard case .hostname(let host) = WebRequestHostParser.parse(Data(request.utf8)) else {
        XCTFail("Expected host")
        continue
      }
      XCTAssertTrue(rules.shouldBlock(host))
    }
  }

  func testEncodedAndUnderscoreHostsMatchExistingRules() {
    let rules = FilterRules(isEnabled: true, domains: ["xn--bcher-kva.example", "blocked.example"])
    let requests = [
      "GET / HTTP/1.1\r\nHost: xn--bcher-kva.example\r\n\r\n",
      "GET http://xn--bcher-kva.example/path HTTP/1.1\r\nHost: cdn.example\r\n\r\n",
      "CONNECT xn--bcher-kva.example:443 HTTP/1.1\r\nHost: cdn.example\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: assets_v2.blocked.example\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: %62locked.example\r\n\r\n",
      "GET http://%62locked.example/path HTTP/1.1\r\nHost: cdn.example\r\n\r\n",
      "CONNECT %62locked.example:443 HTTP/1.1\r\nHost: cdn.example\r\n\r\n",
    ]
    for request in requests {
      guard case .hostname(let host) = WebRequestHostParser.parse(Data(request.utf8)) else {
        XCTFail("Expected host for \(request)")
        continue
      }
      XCTAssertTrue(rules.shouldBlock(host), host)
    }
  }

  func testRejectsImpossibleBinaryMethodPrefixImmediately() {
    for bytes: [UInt8] in [[5], [5, 1, 0, 3, 4], [71, 69, 0]] {
      guard case .notClientHello = WebRequestHostParser.parse(Data(bytes)) else {
        XCTFail("Expected non-HTTP binary data to be released")
        continue
      }
    }
    guard case .needMoreData = WebRequestHostParser.parse(Data("GE".utf8)) else {
      return XCTFail("Expected a valid partial method to wait")
    }
  }

  func testDisabledHTTPRemainsUnknownUntilActivation() {
    guard case .notClientHello = WebRequestHostParser.parse(Data("G".utf8), isEnabled: false) else {
      return XCTFail("Disabled inspection must release a non-TLS first byte")
    }
    let request = Data("GET / HTTP/1.1\r\nHost: allowed.example\r\n\r\n".utf8)
    guard case .notClientHello = WebRequestHostParser.parse(request, isEnabled: false) else {
      return XCTFail("Disabled filtering must inspect TLS only")
    }
    var flows = TrackedWebFlows<String>()
    flows.track("flow", name: nil, for: UUID())
    let enabled = FilterRules(isEnabled: true, domains: ["blocked.example"])
    XCTAssertEqual(flows.removeFlowsToClose(from: .disabled, to: enabled), ["flow"])
    guard case .hostname(let host) = WebRequestHostParser.parse(request, isEnabled: true) else {
      return XCTFail("Enabled filtering must inspect HTTP")
    }
    XCTAssertEqual(host, "allowed.example")
  }

  func testLearnedHostDrivesLaterRuleChanges() {
    let request = Data("GET / HTTP/1.1\r\nHost: blocked.example\r\n\r\n".utf8)
    guard case .hostname(let host) = WebRequestHostParser.parse(request) else {
      return XCTFail("Expected host")
    }
    let id = UUID()
    var flows = TrackedWebFlows<String>()
    flows.track("flow", name: "cdn.example", for: id)
    flows.learn(host, for: id)
    let rules = FilterRules(isEnabled: true, domains: ["blocked.example"])
    XCTAssertEqual(flows.removeFlowsToClose(from: .disabled, to: rules), ["flow"])
  }

  func testAdvancingCallbackChunksFeedHTTPParser() {
    let chunks = ["GET / HTTP/1.1\r\n", "Ho", "st: blocked.", "example\r\n\r\n"]
    var buffer = Data()
    var offset = 0
    for (index, chunk) in chunks.enumerated() {
      let bytes = Data(chunk.utf8)
      XCTAssertEqual(offset, buffer.count)
      buffer.append(bytes)
      offset += bytes.count
      switch WebRequestHostParser.parse(buffer) {
      case .needMoreData(let required):
        XCTAssertLessThan(index, chunks.count - 1)
        XCTAssertGreaterThan(required, buffer.count)
      case .hostname(let hostname):
        XCTAssertEqual(index, chunks.count - 1)
        XCTAssertEqual(hostname, "blocked.example")
      case .notClientHello:
        XCTFail("Unexpected rejection of fragmented HTTP")
      }
    }
  }

  func testAbsoluteFormUsesRequestAuthority() {
    let request = "GET http://blocked.example:8080/path?q=1 HTTP/1.1\r\nHost: cdn.example\r\n\r\n"
    guard case .hostname(let host) = WebRequestHostParser.parse(Data(request.utf8)) else {
      return XCTFail("Expected absolute target host")
    }
    XCTAssertEqual(host, "blocked.example")
  }

  func testConnectUsesTunnelAuthorityInsteadOfHostHeader() {
    for port in [443, 8443] {
      let request = Data(
        "CONNECT Blocked.Example:\(port) HTTP/1.1\r\nHost: cdn.example\r\n\r\n".utf8)
      for length in 0..<request.count {
        guard case .needMoreData = WebRequestHostParser.parse(request.prefix(length)) else {
          XCTFail("Expected more data at \(length)")
          continue
        }
      }
      guard case .hostname(let host) = WebRequestHostParser.parse(request) else {
        XCTFail("Expected CONNECT host")
        continue
      }
      XCTAssertTrue(FilterRules(isEnabled: true, domains: ["blocked.example"]).shouldBlock(host))
    }
  }

  func testRejectsNonHTTPAsSoonAsRequestLineCompletes() {
    for line in ["SSH-2.0-OpenSSH_9.0\r\n", "GET / HTTP/2.0\r\n", "GET /\r\n"] {
      guard case .notClientHello = WebRequestHostParser.parse(Data(line.utf8)) else {
        XCTFail("Expected non-HTTP request line to be released")
        continue
      }
    }
    guard case .needMoreData = WebRequestHostParser.parse(Data("GET / HTTP/1.1\r\n".utf8)) else {
      return XCTFail("Expected a valid request line to wait for headers")
    }
  }

  func testWaitsForCompleteHeaderAndIgnoresBinaryBody() {
    let request = Data("GET / HTTP/1.1\r\nHost: blocked.example\r\n\r\n".utf8)
    for length in 0..<request.count {
      guard case .needMoreData(let count) = WebRequestHostParser.parse(request.prefix(length))
      else {
        XCTFail("Expected more data at \(length)")
        continue
      }
      XCTAssertGreaterThan(count, length)
    }
    var withBody = request
    withBody.append(contentsOf: [0xff, 0x00, 0x16])
    guard case .hostname(let host) = WebRequestHostParser.parse(withBody) else {
      return XCTFail("Expected host before binary body")
    }
    XCTAssertEqual(host, "blocked.example")
  }

  func testRejectsMissingInvalidOrOversizedHeaders() {
    let requests = [
      "GET / HTTP/1.0\r\n\r\n",
      "GET / HTTP/2.0\r\nHost: blocked.example\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: user@blocked.example\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: blocked.example/path\r\n\r\n",
      "CONNECT blocked.example HTTP/1.1\r\nHost: blocked.example\r\n\r\n",
    ]
    for request in requests {
      guard case .notClientHello = WebRequestHostParser.parse(Data(request.utf8)) else {
        XCTFail("Expected rejection: \(request)")
        continue
      }
    }
    let oversized = Data(repeating: 65, count: TLSClientHelloParser.maximumByteCount)
    guard case .notClientHello = WebRequestHostParser.parse(oversized) else {
      return XCTFail("Expected oversized header rejection")
    }
  }

  func testDispatchesTLSClientHelloHostname() {
    let name = Array("blocked.example".utf8)
    let nameEntry: [UInt8] = [0, 0, UInt8(name.count)] + name
    let serverNames: [UInt8] = [0, UInt8(nameEntry.count)] + nameEntry
    let extensions: [UInt8] = [0, 0, 0, UInt8(serverNames.count)] + serverNames
    let hello: [UInt8] =
      [3, 3] + Array(repeating: 0, count: 32)
      + [0, 0, 2, 0x13, 1, 1, 0, 0, UInt8(extensions.count)] + extensions
    let handshake: [UInt8] = [1, 0, 0, UInt8(hello.count)] + hello
    let record = Data([22, 3, 3, 0, UInt8(handshake.count)] + handshake)
    guard case .hostname(let hostname) = WebRequestHostParser.parse(record, isEnabled: false) else {
      return XCTFail("Expected TLS server name")
    }
    XCTAssertEqual(hostname, "blocked.example")
  }

  func testDispatchesTLSRecords() {
    let partial = Data([22, 3, 3, 0, 10])
    guard case .needMoreData(let count) = WebRequestHostParser.parse(partial) else {
      return XCTFail("Expected TLS parser to request the record")
    }
    XCTAssertEqual(count, 15)
  }
}
