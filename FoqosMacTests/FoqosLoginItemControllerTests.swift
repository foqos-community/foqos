import Foundation
import ServiceManagement
import XCTest

@MainActor
final class FoqosLoginItemControllerTests: XCTestCase {
  private final class FakeService {
    var status: SMAppService.Status = .notRegistered
    var statusAfterRegister: SMAppService.Status = .enabled
    var error: Error?
    var registerCount = 0

    var service: FoqosLoginItemController.Service {
      FoqosLoginItemController.Service(
        status: { self.status },
        register: {
          self.registerCount += 1
          if let error = self.error { throw error }
          self.status = self.statusAfterRegister
        },
        unregister: {
          if let error = self.error { throw error }
          self.status = .notRegistered
        }
      )
    }
  }

  private var directory: URL!
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    suiteName = "FoqosLoginItemControllerTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)!
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: directory)
  }

  func testGivenApprovalNeeded_WhenEnabled_ThenRequestedButNotEnabled() {
    let fake = FakeService()
    fake.statusAfterRegister = .requiresApproval
    let controller = makeController(fake)
    controller.setEnabled(true)
    XCTAssertEqual(controller.status, .requiresApproval)
    XCTAssertTrue(controller.isRequested)
    XCTAssertNil(controller.errorMessage)
    controller.setEnabled(false)
    XCTAssertEqual(controller.status, .notRegistered)
    XCTAssertFalse(controller.isRequested)
  }

  func testGivenRegistrationFails_WhenEnabled_ThenErrorStaysUntilNextChange() async throws {
    let fake = FakeService()
    fake.error = NSError(domain: "SMAppServiceErrorDomain", code: 1)
    let diagnostics = MacDiagnostics(directory: directory)
    let controller = makeController(fake, diagnostics: diagnostics)
    controller.setEnabled(true)
    controller.refresh()
    XCTAssertEqual(controller.status, .notRegistered)
    XCTAssertNotNil(controller.errorMessage)
    let state = try await exportedState(diagnostics)
    XCTAssertEqual(state["loginItem"]?["status"], "notRegistered")
    XCTAssertEqual(state["loginItem"]?["errorCode"], "1")
    fake.error = nil
    controller.setEnabled(true)
    XCTAssertEqual(controller.status, .enabled)
    XCTAssertNil(controller.errorMessage)
  }

  func testGivenStatusChangedInSystemSettings_WhenRefreshed_ThenStatusFollowsMacOS() {
    let fake = FakeService()
    fake.status = .enabled
    let controller = makeController(fake)
    fake.status = .notRegistered
    controller.refresh()
    XCTAssertEqual(controller.status, .notRegistered)
    XCTAssertEqual(FoqosLoginItemController.diagnosticName(.notFound), "notFound")
  }

  func testGivenOptOutBeforeSetup_WhenControllerRecreatedAndSetupCompleted_ThenDoesNotRegister() {
    let fake = FakeService()
    fake.status = .enabled
    makeController(fake).setEnabled(false)
    makeController(fake).completeFirstSetup()
    XCTAssertEqual(fake.registerCount, 0)
    XCTAssertEqual(fake.status, .notRegistered)
  }

  func testGivenFailedOptIn_WhenSetupCompleted_ThenRetriesRegistration() {
    let fake = FakeService()
    fake.error = NSError(domain: "fixture", code: 1)
    let controller = makeController(fake)
    controller.setEnabled(true)
    XCTAssertEqual(fake.registerCount, 1)
    XCTAssertNotNil(controller.errorMessage)
    fake.error = nil
    makeController(fake).completeFirstSetup()
    XCTAssertEqual(fake.registerCount, 2)
    XCTAssertEqual(fake.status, .enabled)
  }

  func testGivenOptOutThenOptInFails_WhenSetupCompleted_ThenRetries() {
    let fake = FakeService()
    let controller = makeController(fake)
    controller.setEnabled(false)
    fake.error = NSError(domain: "fixture", code: 1)
    controller.setEnabled(true)
    fake.error = nil
    controller.completeFirstSetup()
    XCTAssertEqual(fake.registerCount, 2)
    XCTAssertEqual(fake.status, .enabled)
  }

  func testGivenNoChoice_WhenSetupCompleted_ThenRequestsLogin() {
    let fake = FakeService()
    makeController(fake).completeFirstSetup()
    XCTAssertEqual(fake.registerCount, 1)
    XCTAssertEqual(fake.status, .enabled)
  }

  func testGivenFailedRegistration_WhenStatusRecovers_ThenClearsErrorAndDiagnostics() async throws {
    let fake = FakeService()
    fake.error = NSError(domain: "fixture", code: 1)
    let diagnostics = MacDiagnostics(directory: directory)
    let controller = makeController(fake, diagnostics: diagnostics)
    controller.setEnabled(true)
    controller.refresh()
    XCTAssertNotNil(controller.errorMessage)
    fake.status = .enabled
    controller.refresh()
    XCTAssertNil(controller.errorMessage)
    let state = try await exportedState(diagnostics)
    XCTAssertEqual(state["loginItem"]?["status"], "enabled")
    XCTAssertNil(state["loginItem"]?["errorCode"])
  }

  func testGivenRevokedApproval_WhenCancelled_ThenRegistrationIsRemoved() {
    let fake = FakeService()
    fake.status = .requiresApproval
    let controller = makeController(fake)
    XCTAssertNotEqual(controller.status, .enabled)
    controller.setEnabled(false)
    XCTAssertEqual(controller.status, .notRegistered)
  }

  func testGivenFirstSetup_WhenRegistrationSucceeds_ThenNoWarning() {
    let fake = FakeService()
    XCTAssertNil(makeController(fake).completeFirstSetup())
    XCTAssertEqual(fake.status, .enabled)
  }

  func testGivenFirstSetup_WhenRegistrationFails_ThenWarningIsReturned() {
    let fake = FakeService()
    fake.error = NSError(domain: "fixture", code: 1)
    guard case .failure = makeController(fake).completeFirstSetup() else {
      return XCTFail("Expected registration failure warning")
    }
  }

  func testGivenFirstSetup_WhenApprovalRequired_ThenWarningIsReturned() {
    let fake = FakeService()
    fake.statusAfterRegister = .requiresApproval
    XCTAssertEqual(makeController(fake).completeFirstSetup(), .approval)
  }

  func testGivenExplicitOptOut_WhenSetupCompleted_ThenNoWarningOrRegistration() {
    let fake = FakeService()
    let controller = makeController(fake)
    controller.setEnabled(false)
    XCTAssertNil(controller.completeFirstSetup())
    XCTAssertEqual(fake.registerCount, 0)
  }

  func testGivenReopenedSetup_WhenCompleted_ThenNoWarningOrRegistration() {
    let fake = FakeService()
    XCTAssertNil(makeController(fake).completeFirstSetup(isCompleted: true))
    XCTAssertEqual(fake.registerCount, 0)
  }

  private func makeController(_ fake: FakeService, diagnostics: MacDiagnostics? = nil)
    -> FoqosLoginItemController
  {
    let diagnostics = diagnostics ?? MacDiagnostics(directory: directory)
    addTeardownBlock { diagnostics.flush() }
    return FoqosLoginItemController(
      service: fake.service, diagnostics: diagnostics, defaults: defaults)
  }

  private func exportedState(_ diagnostics: MacDiagnostics) async throws
    -> [String: [String: String]]
  {
    let files = try unpackDiagnosticsArchive(try await diagnostics.exportArchive(), in: directory)
    let stateFile = files.appendingPathComponent("state.json")
    return try JSONDecoder().decode(
      [String: [String: String]].self, from: Data(contentsOf: stateFile))
  }
}
