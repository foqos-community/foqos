import Foundation

final class FilterStatusListener: NSObject, NSXPCListenerDelegate, FilterStatusProtocol {
  static let shared = FilterStatusListener()
  private var listener: NSXPCListener?
  private let lock = NSLock()
  private weak var provider: FilterDataProvider?

  func start() {
    guard let network = Bundle.main.infoDictionary?["NetworkExtension"] as? [String: Any],
      let service = network["NEMachServiceName"] as? String,
      let team = Bundle.main.object(forInfoDictionaryKey: "FoqosTeamIdentifier") as? String,
      FilterStatusIdentity.requirement(identifier: "dev.ambitionsoftware.foqos.mac", team: team)
        != nil
    else { return }
    let listener = NSXPCListener(machServiceName: service)
    listener.delegate = self
    self.listener = listener
    listener.resume()
  }

  func setProvider(_ provider: FilterDataProvider?) {
    lock.lock()
    self.provider = provider
    lock.unlock()
  }

  func appliedRulesDigest(reply: @escaping (String?) -> Void) {
    lock.lock()
    let provider = self.provider
    lock.unlock()
    reply(provider?.appliedRulesDigest)
  }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection)
    -> Bool
  {
    guard let team = Bundle.main.object(forInfoDictionaryKey: "FoqosTeamIdentifier") as? String,
      let requirement = FilterStatusIdentity.requirement(
        identifier: "dev.ambitionsoftware.foqos.mac", team: team)
    else { return false }
    connection.setCodeSigningRequirement(requirement)
    connection.exportedInterface = NSXPCInterface(with: FilterStatusProtocol.self)
    connection.exportedObject = self
    connection.resume()
    return true
  }
}
