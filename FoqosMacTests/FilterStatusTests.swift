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
