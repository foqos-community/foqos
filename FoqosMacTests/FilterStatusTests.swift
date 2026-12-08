import XCTest

final class FilterStatusTests: XCTestCase {
  func testDigestReflectsNormalizedRules() {
    let first = FilterRules(isEnabled: true, domains: ["Example.com.", "example.com"])
    let equivalent = FilterRules(isEnabled: true, domains: ["example.com"])
    let changed = FilterRules(isEnabled: true, domains: ["other.example"])
    XCTAssertEqual(first.digest, equivalent.digest)
    XCTAssertNotEqual(first.digest, changed.digest)
    XCTAssertNotEqual(first.digest, FilterRules.disabled.digest)
  }

  func testStaleAndUnavailableRepliesCannotConfirmRules() {
    var state = AppliedRulesState()
    let first = state.generation
    state.invalidate()
    state.invalidate()
    state.receive("a", expected: "a", generation: first)
    XCTAssertFalse(state.isApplied)
    state.receive(nil, expected: "a", generation: state.generation)
    XCTAssertFalse(state.isApplied)
    state.receive("b", expected: "a", generation: state.generation)
    XCTAssertFalse(state.isApplied)
    state.receive("a", expected: "a", generation: state.generation)
    XCTAssertTrue(state.isApplied)
    state.invalidate()
    XCTAssertFalse(state.isApplied)
  }

  func testIdentityRejectsRequirementInjection() {
    XCTAssertNotNil(
      FilterStatusIdentity.requirement(identifier: "dev.example.filter", team: "TEAM123"))
    XCTAssertNil(FilterStatusIdentity.requirement(identifier: "bad\" or true", team: "TEAM123"))
    XCTAssertNil(FilterStatusIdentity.requirement(identifier: "dev.example", team: ""))
  }
}

private final class SilentFilterListener: NSObject, NSXPCListenerDelegate, FilterStatusProtocol {
  let requested: XCTestExpectation
  let invalidated: XCTestExpectation
  private var connection: NSXPCConnection?

  init(requested: XCTestExpectation, invalidated: XCTestExpectation) {
    self.requested = requested
    self.invalidated = invalidated
  }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection)
    -> Bool
  {
    self.connection = connection
    connection.exportedInterface = NSXPCInterface(with: FilterStatusProtocol.self)
    connection.exportedObject = self
    connection.invalidationHandler = { [invalidated] in invalidated.fulfill() }
    connection.resume()
    return true
  }

  func appliedRulesDigest(reply: @escaping (String?) -> Void) {
    requested.fulfill()
  }
}

extension FilterStatusTests {
  func testSilentProviderTimesOutOnceAndClosesConnection() {
    let requested = expectation(description: "request received")
    let invalidated = expectation(description: "connection invalidated")
    let completed = expectation(description: "waiting result")
    completed.assertForOverFulfill = true
    let delegate = SilentFilterListener(requested: requested, invalidated: invalidated)
    let listener = NSXPCListener.anonymous()
    listener.delegate = delegate
    listener.resume()
    let start = Date()
    let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    let client = FilterStatusClient(connection: connection) { digest in
      XCTAssertNil(digest)
      XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 3.8)
      completed.fulfill()
    }
    client.start()
    wait(for: [requested, completed, invalidated], timeout: 8)
    client.cancel()
    let settled = expectation(description: "late events drained")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { settled.fulfill() }
    wait(for: [settled], timeout: 1)
    listener.invalidate()
    withExtendedLifetime(delegate) {}
  }
}
