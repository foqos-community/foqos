import Foundation
import XCTest

final class TrackedWebFlowsTests: XCTestCase {
  private let off = FilterRules.disabled
  private let blocked = FilterRules(isEnabled: true, domains: ["blocked.example"])
  private let other = FilterRules(isEnabled: true, domains: ["other.example"])

  func testGivenRuleTransitions_WhenSelectingFlows_ThenOnlyNewlyBlockedAndActivationUnknownClose() {
    let paused = FilterRules(isEnabled: false, domains: ["blocked.example"])
    let cases: [(FilterRules, FilterRules, Set<String>)] = [
      (off, blocked, ["blocked", "unknown"]),
      (paused, blocked, ["blocked", "unknown"]),
      (other, blocked, ["blocked"]),
      (blocked, blocked, []),
      (blocked, off, []),
    ]
    for (old, new, expected) in cases {
      var flows = TrackedWebFlows<String>()
      flows.track("blocked", name: "WWW.Blocked.Example.", for: UUID())
      flows.track("allowed", name: "allowed.example", for: UUID())
      flows.track("unknown", name: nil, for: UUID())
      XCTAssertEqual(Set(flows.removeFlowsToClose(from: old, to: new)), expected)
      XCTAssertEqual(flows.count, 3 - expected.count)
    }
  }

  func testGivenBlankObservedNames_WhenRulesChange_ThenTheyBehaveAsUnknown() {
    for old in [off, other] {
      var flows = TrackedWebFlows<String>()
      for (flow, name) in [("nil", nil), ("empty", ""), ("space", " \n ")] as [(String, String?)] {
        flows.track(flow, name: name, for: UUID())
      }
      let learnedID = UUID()
      flows.track("learned", name: "cdn.example", for: learnedID)
      flows.learn(" \n ", for: learnedID)
      flows.track("blocked", name: " WWW.Blocked.Example. ", for: UUID())
      let expected: Set<String> =
        old.isEnabled
        ? ["blocked"]
        : [
          "nil", "empty", "space", "learned", "blocked",
        ]
      XCTAssertEqual(Set(flows.removeFlowsToClose(from: old, to: blocked)), expected)
    }
  }

  func testGivenSocketAlias_WhenSNILearned_ThenUsesSNIForSelection() {
    var flows = TrackedWebFlows<String>()
    let id = UUID()
    flows.track("flow", name: "cdn.example", for: id)
    flows.learn("sub.blocked.example", for: id)
    XCTAssertEqual(flows.removeFlowsToClose(from: off, to: blocked), ["flow"])
  }

  func testGivenCapacity_WhenRemovingOrSelecting_ThenSlotsAreReused() {
    var flows = TrackedWebFlows<Int>()
    let ids = (0...8_192).map { _ in UUID() }
    for index in 0..<8_192 {
      flows.track(index, name: index == 0 ? "blocked.example" : "allowed.example", for: ids[index])
    }
    flows.track(8_192, name: "blocked.example", for: ids[8_192])
    flows.learn("blocked.example", for: ids[8_192])
    XCTAssertEqual(flows.count, 8_192)
    XCTAssertEqual(flows.removeFlowsToClose(from: off, to: blocked), [0])
    flows.track(8_192, name: "allowed.example", for: ids[8_192])
    XCTAssertEqual(flows.count, 8_192)
    flows.remove(ids[1])
    XCTAssertEqual(flows.count, 8_191)
    flows.track(1, name: nil, for: ids[1])
    XCTAssertEqual(flows.count, 8_192)
  }
}
