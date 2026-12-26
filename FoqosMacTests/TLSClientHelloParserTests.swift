import Darwin
import Network
import Security
import XCTest

final class TLSClientHelloParserTests: XCTestCase {
  func testParsesClientHelloFromSupportedTLSVersions() throws {
    let configurations: [(name: String, version: tls_protocol_version_t)] = [
      ("TLS 1.2", .TLSv12),
      ("TLS 1.3", .TLSv13),
    ]

    for configuration in configurations {
      let clientHello = try captureClientHello(
        serverName: "Blocked.Example.com",
        version: configuration.version
      )

      guard case .hostname(let hostname) = TLSClientHelloParser.parse(clientHello) else {
        XCTFail("Failed to parse the \(configuration.name) ClientHello")
        continue
      }

      XCTAssertEqual(hostname, "blocked.example.com", configuration.name)
    }
  }

  func testPopularSiteClientHellosMatchBlockingRules() throws {
    let rules = FilterRules(
      isEnabled: true,
      domains: ["youtube.com", "x.com", "facebook.com"]
    )
    let hostnames = [
      "www.youtube.com",
      "x.com",
      "m.facebook.com",
    ]

    for hostname in hostnames {
      let clientHello = try captureClientHello(
        serverName: hostname,
        version: .TLSv13
      )

      guard case .hostname(let parsedHostname) = TLSClientHelloParser.parse(clientHello) else {
        XCTFail("Failed to parse the ClientHello for \(hostname)")
        continue
      }

      XCTAssertTrue(rules.shouldBlock(parsedHostname), hostname)
    }

    XCTAssertFalse(rules.shouldBlock("notyoutube.com"))
    XCTAssertFalse(rules.shouldBlock("example.com"))
  }

  func testGivenCDNAlias_WhenInspectingTLS_ThenOnlyBlockedServerNamesMatch() throws {
    let rules = FilterRules(isEnabled: true, domains: ["reddit.com"])
    let decision = WebFlowDecision.evaluate(
      hostname: "reddit.map.fastly.net", port: "443", socketProtocol: IPPROTO_TCP, rules: rules)
    XCTAssertEqual(decision, .inspectData)

    for (serverName, shouldBlock) in [("www.reddit.com", true), ("example.com", false)] {
      let hello = try captureClientHello(serverName: serverName, version: .TLSv13)
      guard case .hostname(let hostname) = TLSClientHelloParser.parse(hello) else {
        XCTFail("Missing TLS server name for \(serverName)")
        continue
      }
      XCTAssertEqual(rules.shouldBlock(hostname), shouldBlock, serverName)
    }
  }

  func testGivenDisabledRules_WhenTLSCallbacksLearnSNI_ThenActivationClosesOnlyBlockedFlow() throws
  {
    let paused = FilterRules(isEnabled: false, domains: ["blocked.example"])
    let enabled = FilterRules(isEnabled: true, domains: ["blocked.example"])
    for port in ["443", "8443"] {
      var flows = TrackedWebFlows<String>()
      let id = UUID()
      let decision = WebFlowDecision.evaluate(
        hostname: "cdn.example", port: port, socketProtocol: IPPROTO_TCP, rules: paused)
      XCTAssertEqual(decision, .inspectData)
      flows.track("blocked", name: "cdn.example", for: id)
      flows.track("unrelated", name: "unrelated.example", for: UUID())
      let hello = try captureClientHello(serverName: "www.blocked.example", version: .TLSv13)
      var buffer = Data()
      let splits = [1, min(5, hello.count), hello.count]
      for (start, end) in zip([0] + splits.dropLast(), splits) {
        buffer.append(hello[start..<end])
        if end < hello.count {
          guard case .needMoreData = WebRequestHostParser.parse(buffer, isEnabled: false) else {
            XCTFail("Expected an incomplete ClientHello")
            continue
          }
        }
      }
      guard case .hostname(let hostname) = WebRequestHostParser.parse(buffer, isEnabled: false)
      else {
        XCTFail("Missing TLS server name on port \(port)")
        continue
      }
      flows.learn(hostname, for: id)
      XCTAssertFalse(WebFlowDecision.shouldBlock(hostname, rules: paused))
      XCTAssertEqual(flows.removeFlowsToClose(from: paused, to: enabled), ["blocked"])
      XCTAssertEqual(flows.count, 1)
    }
  }

  func testRequestsMoreBytesForFragmentedClientHello() throws {
    let clientHello = try captureClientHello(
      serverName: "fragmented.example.com",
      version: .TLSv13
    )

    for byteCount in [0, 1, 4, clientHello.count - 1] {
      guard
        case .needMoreData(let requiredByteCount) =
          TLSClientHelloParser.parse(clientHello.prefix(byteCount))
      else {
        XCTFail("Expected \(byteCount) bytes to be treated as an incomplete ClientHello")
        continue
      }

      XCTAssertGreaterThan(requiredByteCount, byteCount)
    }
  }

  func testGivenShortPrefixes_WhenInspecting_ThenRejectsNonTLSAndWaitsForPlausibleTLS() {
    XCTAssertEqual(TLSClientHelloParser.initialPeekByteCount(isEnabled: false), 1)
    XCTAssertEqual(TLSClientHelloParser.initialPeekByteCount(isEnabled: true), 5)
    for count in 1...4 {
      guard case .notClientHello = TLSClientHelloParser.parse(Data("GET ".utf8.prefix(count)))
      else {
        XCTFail("Expected a non-TLS prefix of length \(count) to be rejected")
        continue
      }
    }
    for data in [Data(), Data([22]), Data([22, 3, 3, 0])] {
      guard case .needMoreData(let count) = TLSClientHelloParser.parse(data) else {
        XCTFail("Expected an incomplete TLS prefix to wait for more data")
        continue
      }
      XCTAssertEqual(count, 5)
    }
  }

  func testRejectsPlainTCPData() {
    let request = Data("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".utf8)

    guard case .notClientHello = TLSClientHelloParser.parse(request) else {
      XCTFail("Expected plain TCP data not to be treated as a TLS ClientHello")
      return
    }
  }

  private func captureClientHello(
    serverName: String,
    version: tls_protocol_version_t
  ) throws -> Data {
    let queue = DispatchQueue(label: "TLSClientHelloParserTests.capture")
    let listener = try NWListener(using: .tcp, on: .any)
    let completion = expectation(description: "Capture \(serverName) ClientHello")
    let lock = NSLock()
    var capturedData: Data?
    var capturedError: Error?
    var clientConnection: NWConnection?
    var serverConnection: NWConnection?
    var isComplete = false

    func finish(data: Data? = nil, error: Error? = nil) {
      lock.lock()
      defer {
        lock.unlock()
      }

      guard !isComplete else {
        return
      }

      isComplete = true
      capturedData = data
      capturedError = error
      completion.fulfill()
    }

    func receiveClientHello(from connection: NWConnection, data: Data = Data()) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_535) {
        content, _, isComplete, error in
        var receivedData = data
        if let content {
          receivedData.append(content)
        }

        switch TLSClientHelloParser.parse(receivedData) {
        case .hostname, .notClientHello:
          finish(data: receivedData)
        case .needMoreData:
          if let error {
            finish(error: error)
          } else if isComplete {
            finish(error: CaptureError.connectionClosed)
          } else {
            receiveClientHello(from: connection, data: receivedData)
          }
        }
      }
    }

    listener.newConnectionHandler = { connection in
      serverConnection = connection
      connection.start(queue: queue)
      receiveClientHello(from: connection)
    }

    listener.stateUpdateHandler = { state in
      switch state {
      case .ready:
        guard let port = listener.port else {
          finish(error: CaptureError.listenerHasNoPort)
          return
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(
          tlsOptions.securityProtocolOptions,
          serverName
        )
        sec_protocol_options_set_min_tls_protocol_version(
          tlsOptions.securityProtocolOptions,
          version
        )
        sec_protocol_options_set_max_tls_protocol_version(
          tlsOptions.securityProtocolOptions,
          version
        )

        let parameters = NWParameters(
          tls: tlsOptions,
          tcp: NWProtocolTCP.Options()
        )
        let connection = NWConnection(
          host: .ipv4(.loopback),
          port: port,
          using: parameters
        )
        clientConnection = connection
        connection.stateUpdateHandler = { state in
          if case .failed(let error) = state {
            finish(error: error)
          }
        }
        connection.start(queue: queue)

      case .failed(let error):
        finish(error: error)
      default:
        break
      }
    }

    listener.start(queue: queue)
    let waitResult = XCTWaiter.wait(for: [completion], timeout: 5)

    clientConnection?.cancel()
    serverConnection?.cancel()
    listener.cancel()

    guard waitResult == .completed else {
      throw CaptureError.timedOut
    }

    if let capturedError {
      throw capturedError
    }

    guard let capturedData else {
      throw CaptureError.noData
    }

    return capturedData
  }
}

private enum CaptureError: Error {
  case connectionClosed
  case listenerHasNoPort
  case noData
  case timedOut
}
