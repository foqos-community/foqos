import Foundation
import ServiceManagement
import XCTest

@MainActor
final class FoqosLoginItemControllerTests: XCTestCase {
  private final class FakeService {
    var status: SMAppService.Status = .notRegistered
    var statusAfterRegister: SMAppService.Status = .enabled
    var error: Error?

    var service: FoqosLoginItemController.Service {
      FoqosLoginItemController.Service(
        status: { self.status },
        register: {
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

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  override func tearDown() {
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

  private func makeController(_ fake: FakeService, diagnostics: MacDiagnostics? = nil)
    -> FoqosLoginItemController
  {
    FoqosLoginItemController(
      service: fake.service, diagnostics: diagnostics ?? MacDiagnostics(directory: directory))
  }

  private func exportedState(_ diagnostics: MacDiagnostics) async throws
    -> [String: [String: String]]
  {
    let archive = try await diagnostics.exportArchive()
    let unpacked = directory.appendingPathComponent("unpacked")
    let zip = directory.appendingPathComponent("export.zip")
    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
    try archive.write(to: zip)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", zip.path, unpacked.path]
    try process.run()
    process.waitUntilExit()
    let stateFile = try XCTUnwrap(
      FileManager.default.enumerator(at: unpacked, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.first { $0.lastPathComponent == "state.json" })
    return try JSONDecoder().decode(
      [String: [String: String]].self, from: Data(contentsOf: stateFile))
  }
}
