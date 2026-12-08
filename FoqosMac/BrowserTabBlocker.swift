// Adapted from Zone (https://github.com/morajabi/zone).
// MIT License
//
// Copyright (c) 2026 Mo Rajabi
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
import AppKit
import Carbon
import Foundation

enum BrowserAccess: Equatable, Sendable {
  case notRunning, notDetermined, checking, connected, denied
  case failed(Int32)
}

struct AppleEventTransport: BrowserTransport {
  let pid: pid_t
  let launchDate: Date?
  var dispatch:
    (NSAppleEventDescriptor, NSAppleEventDescriptor.SendOptions, TimeInterval) throws ->
      NSAppleEventDescriptor = {
        try $0.sendEvent(options: $1, timeout: $2)
      }
  private var target: NSAppleEventDescriptor { NSAppleEventDescriptor(processIdentifier: pid) }

  func windows(_ browser: SupportedBrowser) throws -> [NSAppleEventDescriptor] {
    elements(try send("getd", object: all(browser.windowClass)))
  }

  func tabs(_ browser: SupportedBrowser, window: NSAppleEventDescriptor) throws
    -> [NSAppleEventDescriptor]
  {
    elements(try send("getd", object: all(browser.tabClass, in: window)))
  }

  func address(_ browser: SupportedBrowser, tab: NSAppleEventDescriptor) throws -> String? {
    try send("getd", object: property(browser.urlProperty, of: tab)).stringValue
  }

  func prepareWrite(_ browser: SupportedBrowser) throws {
    guard let process = NSRunningApplication(processIdentifier: pid),
      process.bundleIdentifier == browser.id, process.launchDate == launchDate
    else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(procNotFound)) }
  }

  func setAddress(_ address: String, browser: SupportedBrowser, tab: NSAppleEventDescriptor) throws
  {
    _ = try send(
      "setd", object: property(browser.urlProperty, of: tab), value: .init(string: address))
  }

  private func elements(_ value: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
    guard value.descriptorType == typeAEList else { return [value] }
    return (0..<value.numberOfItems).compactMap { value.atIndex($0 + 1) }
  }

  private func send(
    _ command: String, object: NSAppleEventDescriptor, value: NSAppleEventDescriptor? = nil
  ) throws -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
      eventClass: code("core"), eventID: code(command), targetDescriptor: target,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    event.setParam(object, forKeyword: keyDirectObject)
    if let value { event.setParam(value, forKeyword: keyAEData) }
    let reply = try dispatch(event, browserBackgroundSendOptions, 1)
    if let error = reply.paramDescriptor(forKeyword: keyErrorNumber), error.int32Value != 0 {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(error.int32Value))
    }
    return reply.paramDescriptor(forKeyword: keyDirectObject) ?? .null()
  }

  private func all(_ type: String, in container: NSAppleEventDescriptor = .null())
    -> NSAppleEventDescriptor
  {
    let ordinal = NSAppleEventDescriptor(
      descriptorType: typeAbsoluteOrdinal,
      data: NSAppleEventDescriptor(enumCode: OSType(kAEAll)).data)!
    return specifier(
      want: code(type), container: container, form: OSType(formAbsolutePosition), key: ordinal)
  }

  private func property(_ name: String, of container: NSAppleEventDescriptor)
    -> NSAppleEventDescriptor
  {
    specifier(
      want: typeProperty, container: container, form: OSType(formPropertyID),
      key: .init(typeCode: code(name)))
  }

  private func specifier(
    want: OSType, container: NSAppleEventDescriptor, form: OSType, key: NSAppleEventDescriptor
  ) -> NSAppleEventDescriptor {
    let record = NSAppleEventDescriptor.record()
    record.setDescriptor(.init(typeCode: want), forKeyword: AEKeyword(keyAEDesiredClass))
    record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
    record.setDescriptor(.init(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
    record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
    return record.coerce(toDescriptorType: typeObjectSpecifier)!
  }

  private func code(_ value: String) -> OSType { value.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
}

private func browserPermission(pid: pid_t, prompt: Bool) -> BrowserAccess {
  let target = NSAppleEventDescriptor(processIdentifier: pid)
  let status = AEDeterminePermissionToAutomateTarget(
    target.aeDesc, typeWildCard, typeWildCard, prompt)
  switch status {
  case noErr: return .connected
  case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
  case OSStatus(errAEEventNotPermitted): return .denied
  case OSStatus(procNotFound): return .notRunning
  default: return .failed(status)
  }
}

struct BrowserProcess {
  let processIdentifier: pid_t
  let launchDate: Date?
}

@MainActor
final class BrowserTabBlocker: ObservableObject {
  @Published private(set) var installed: [SupportedBrowser] = []
  @Published private(set) var access: [String: BrowserAccess] = [:]
  private let policy = BrowserTabPolicy()
  private let isInstalled: (String) -> Bool
  private let running: (String) -> BrowserProcess?
  private let permission: (pid_t, Bool) -> BrowserAccess
  private let workers = Dictionary(
    uniqueKeysWithValues: SupportedBrowser.all.map {
      ($0.id, DispatchQueue(label: "foqos.browser.\($0.id)"))
    })
  private let consentQueue = DispatchQueue(label: "foqos.browser.consent")
  private var statusRequests: [String: UUID] = [:]
  private var scanning: Set<String> = []
  private var timer: Timer?

  init(
    isInstalled: @escaping (String) -> Bool = {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
    },
    running: @escaping (String) -> BrowserProcess? = { id in
      NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map {
        BrowserProcess(processIdentifier: $0.processIdentifier, launchDate: $0.launchDate)
      }
    },
    permission: @escaping (pid_t, Bool) -> BrowserAccess = browserPermission
  ) {
    self.isInstalled = isInstalled
    self.running = running
    self.permission = permission
    refresh()
  }

  deinit { timer?.invalidate() }

  func update(rules: FilterRules) {
    policy.update(rules)
    if rules.isEnabled {
      if timer == nil {
        let next = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
          Task { @MainActor in self?.scan() }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
      }
      scan()
    } else {
      timer?.invalidate()
      timer = nil
    }
  }

  func refresh() {
    installed = SupportedBrowser.all.filter { isInstalled($0.id) }
    for browser in installed where access[browser.id] != .checking {
      let receive = statusHandler(for: browser)
      guard
        let app = running(browser.id),
        let queue = workers[browser.id]
      else {
        receive(.notRunning)
        continue
      }
      let pid = app.processIdentifier
      let permission = permission
      queue.async {
        let result = permission(pid, false)
        Task { @MainActor in receive(result) }
      }
    }
  }

  func requestAccess(_ browser: SupportedBrowser) {
    guard access[browser.id] != .checking else { return }
    let receive = statusHandler(for: browser)
    receive(.checking)
    Task { [self] in
      do {
        let app: BrowserProcess
        if let runningApp = running(browser.id) {
          app = runningApp
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) {
          let configuration = NSWorkspace.OpenConfiguration()
          configuration.activates = false
          let launched = try await NSWorkspace.shared.openApplication(
            at: url, configuration: configuration)
          app = BrowserProcess(
            processIdentifier: launched.processIdentifier, launchDate: launched.launchDate)
        } else {
          receive(.notRunning)
          return
        }
        let pid = app.processIdentifier
        let permission = permission
        consentQueue.async {
          let result = permission(pid, true)
          Task { @MainActor in receive(result) }
        }
      } catch {
        receive(.failed(Int32(clamping: (error as NSError).code)))
      }
    }
  }

  func openAutomationSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    {
      NSWorkspace.shared.open(url)
    }
  }

  private func statusHandler(for browser: SupportedBrowser) -> @MainActor (BrowserAccess) -> Void {
    let request = UUID()
    statusRequests[browser.id] = request
    return { [weak self] result in
      guard let self, self.statusRequests[browser.id] == request else { return }
      self.access[browser.id] = result
    }
  }

  private func scan() {
    guard policy.isEnabled else { return }
    for browser in SupportedBrowser.all
    where !scanning.contains(browser.id) && access[browser.id] != .checking {
      let receive = statusHandler(for: browser)
      guard
        let app = running(browser.id),
        let queue = workers[browser.id]
      else {
        if let current = access[browser.id], current != .notRunning {
          receive(.notRunning)
        }
        continue
      }
      guard let page = Bundle.main.url(forResource: "Blocked", withExtension: "html") else {
        receive(.failed(-43))
        continue
      }
      scanning.insert(browser.id)
      let pid = app.processIdentifier
      let launchDate = app.launchDate
      let policy = policy
      let permission = permission
      queue.async { [weak self] in
        var result = permission(pid, false)
        if result == .connected {
          do {
            try sweep(
              browser: browser, transport: AppleEventTransport(pid: pid, launchDate: launchDate),
              policy: policy, page: page
            )
          } catch {
            let code = Int32(clamping: (error as NSError).code)
            switch code {
            case -1728: break
            case -1744: result = .notDetermined
            case -1743: result = .denied
            case -600: result = .notRunning
            default: result = .failed(code)
            }
          }
        }
        let finalResult = result
        Task { @MainActor [weak self] in
          self?.scanning.remove(browser.id)
          receive(finalResult)
        }
      }
    }
  }
}
