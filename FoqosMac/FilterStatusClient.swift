import Foundation

final class FilterStatusClient {
  private let connection: NSXPCConnection
  private let lock = NSLock()
  private var completed = false
  private var completion: ((String?) -> Void)?

  convenience init?(completion: @escaping (String?) -> Void) {
    let url = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Library/SystemExtensions/\(FilterStatusIdentity.extensionIdentifier).systemextension"
    )
    guard let bundle = Bundle(url: url),
      let team = bundle.object(forInfoDictionaryKey: "FoqosTeamIdentifier") as? String,
      let network = bundle.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any],
      let service = network["NEMachServiceName"] as? String, !service.isEmpty,
      let requirement = FilterStatusIdentity.requirement(
        identifier: FilterStatusIdentity.extensionIdentifier, team: team)
    else { return nil }
    let connection = NSXPCConnection(machServiceName: service, options: [])
    connection.setCodeSigningRequirement(requirement)
    self.init(connection: connection, completion: completion)
  }

  init(connection: NSXPCConnection, completion: @escaping (String?) -> Void) {
    self.connection = connection
    self.completion = completion
    connection.remoteObjectInterface = NSXPCInterface(with: FilterStatusProtocol.self)
  }

  func start() {
    connection.invalidationHandler = { [weak self] in self?.finish(nil) }
    connection.interruptionHandler = { [weak self] in self?.finish(nil) }
    connection.resume()
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.finish(nil) }
    let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in self?.finish(nil) }
    (proxy as? FilterStatusProtocol)?.appliedRulesDigest { [weak self] digest in
      self?.finish(digest)
    }
  }

  func cancel() { finish(nil) }

  private func finish(_ digest: String?) {
    lock.lock()
    guard !completed else {
      lock.unlock()
      return
    }
    completed = true
    let callback = completion
    completion = nil
    lock.unlock()
    connection.invalidate()
    DispatchQueue.main.async { callback?(digest) }
  }
}
