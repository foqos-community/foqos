import Foundation
import XCTest

final class FoqosRuleSaveQuitTests: XCTestCase {
  private final class SaveFixture {
    var requests: [FilterRules] = []
    var callbacks: [(Error?) -> Void] = []

    func save(_ rules: FilterRules, completion: @escaping (Error?) -> Void) {
      requests.append(rules)
      callbacks.append(completion)
    }

    func finish(_ error: Error? = nil) {
      callbacks.removeFirst()(error)
    }
  }

  func testSystemQuitWaitsForFinalCoalescedRulesWithoutChangingThem() {
    let fixture = SaveFixture()
    let manager = makeManager(fixture)
    let first = FilterRules(isEnabled: true, domains: ["first.example"])
    let newest = FilterRules(isEnabled: true, domains: ["newest.example"])
    manager.setRules(first)
    var replies: [Bool] = []
    XCTAssertTrue(manager.prepareToQuit(isSystemQuit: true) { replies.append($0) })
    manager.setRules(newest)
    fixture.finish()
    XCTAssertEqual(fixture.requests, [first, newest])
    XCTAssertTrue(replies.isEmpty)
    fixture.finish()
    XCTAssertEqual(replies, [true])
  }

  func testFailedSaveAllowsSystemQuitButNotOrdinaryQuit() {
    let fixture = SaveFixture()
    let manager = makeManager(fixture)
    manager.setRules(.disabled)
    var result: Bool?
    XCTAssertTrue(manager.prepareToQuit(isSystemQuit: true) { result = $0 })
    fixture.finish(NSError(domain: "fixture", code: 1))
    XCTAssertEqual(result, false)
    XCTAssertTrue(
      MacQuitPolicy.allowsQuit(isSystemQuit: true, saveSucceeded: false, isLocked: true))
    XCTAssertFalse(
      MacQuitPolicy.allowsQuit(isSystemQuit: false, saveSucceeded: false, isLocked: false))
    XCTAssertFalse(
      MacQuitPolicy.allowsQuit(isSystemQuit: false, saveSucceeded: true, isLocked: true))
    XCTAssertTrue(
      MacQuitPolicy.allowsQuit(isSystemQuit: false, saveSucceeded: true, isLocked: false))
  }

  func testNoPendingSystemSaveDoesNotStartAnotherWrite() {
    let fixture = SaveFixture()
    let manager = makeManager(fixture)
    XCTAssertFalse(manager.prepareToQuit(isSystemQuit: true) { _ in XCTFail("Unexpected reply") })
    XCTAssertTrue(fixture.requests.isEmpty)
  }

  func testOrdinaryQuitRetriesFailedCurrentRules() {
    let fixture = SaveFixture()
    let manager = makeManager(fixture)
    manager.setRules(.disabled)
    fixture.finish(NSError(domain: "fixture", code: 1))
    var result: Bool?
    XCTAssertTrue(manager.prepareToQuit(isSystemQuit: false) { result = $0 })
    XCTAssertEqual(fixture.requests, [.disabled, .disabled])
    fixture.finish()
    XCTAssertEqual(result, true)
  }

  private func makeManager(_ fixture: SaveFixture) -> FoqosFilterManager {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return FoqosFilterManager(
      diagnostics: MacDiagnostics(directory: directory), fixtureSave: fixture.save)
  }
}
