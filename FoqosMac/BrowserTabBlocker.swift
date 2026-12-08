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

private struct AppleEventTransport: BrowserTransport {
  let pid: pid_t
  let launchDate: Date?
  private var target: NSAppleEventDescriptor { NSAppleEventDescriptor(processIdentifier: pid) }

  func windows(_ browser: SupportedBrowser) throws -> [NSAppleEventDescriptor] {
    elements(try get(all(browser.windowClass)))
  }

  func tabs(_ browser: SupportedBrowser, window: NSAppleEventDescriptor) throws
    -> [NSAppleEventDescriptor]
  {
    elements(try get(all(browser.tabClass, in: window)))
  }

  func address(_ browser: SupportedBrowser, tab: NSAppleEventDescriptor) throws -> String? {
    try get(property(browser.urlProperty, of: tab)).stringValue
  }

  func prepareWrite(_ browser: SupportedBrowser) throws {
    guard let process = NSRunningApplication(processIdentifier: pid),
      process.bundleIdentifier == browser.id, process.launchDate == launchDate
    else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(procNotFound)) }
    switch browserPermission(pid: pid, prompt: false) {
    case .connected: break
    case .denied, .notDetermined:
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(errAEEventNotPermitted))
    case .failed(let code): throw NSError(domain: NSOSStatusErrorDomain, code: Int(code))
    default: throw NSError(domain: NSOSStatusErrorDomain, code: Int(procNotFound))
    }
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

  private func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
    try send("getd", object: object)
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
    let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1)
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

@MainActor
final class BrowserTabBlocker: ObservableObject {
  @Published private(set) var installed: [SupportedBrowser] = []
  @Published private(set) var access: [String: BrowserAccess] = [:]
  private let policy = BrowserTabPolicy()
  private let workers = Dictionary(
    uniqueKeysWithValues: SupportedBrowser.all.map {
      ($0.id, DispatchQueue(label: "foqos.browser.\($0.id)"))
    })
  private let consentQueue = DispatchQueue(label: "foqos.browser.consent")
  private var scanning: Set<String> = []
  private var checking: Set<String> = []
  private var timer: Timer?

  init() { refresh() }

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
    installed = SupportedBrowser.all.filter {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil
    }
    for browser in installed where !checking.contains(browser.id) {
      guard
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.id).first,
        let queue = workers[browser.id]
      else {
        access[browser.id] = .notRunning
        continue
      }
      let pid = app.processIdentifier
      queue.async { [weak self] in
        let result = browserPermission(pid: pid, prompt: false)
        Task { @MainActor [weak self] in
          guard let self, !self.checking.contains(browser.id), !self.scanning.contains(browser.id)
          else { return }
          self.access[browser.id] = result
        }
      }
    }
  }

  func requestAccess(_ browser: SupportedBrowser) {
    guard checking.insert(browser.id).inserted else { return }
    access[browser.id] = .checking
    Task { [self] in
      do {
        let app: NSRunningApplication
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.id)
          .first
        {
          app = running
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) {
          let configuration = NSWorkspace.OpenConfiguration()
          configuration.activates = false
          app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else {
          checking.remove(browser.id)
          access[browser.id] = .notRunning
          return
        }
        let pid = app.processIdentifier
        consentQueue.async { [weak self] in
          let result = browserPermission(pid: pid, prompt: true)
          Task { @MainActor [weak self] in
            self?.checking.remove(browser.id)
            self?.access[browser.id] = result
          }
        }
      } catch {
        checking.remove(browser.id)
        access[browser.id] = .failed(Int32(clamping: (error as NSError).code))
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

  private func scan() {
    guard policy.isEnabled else { return }
    for browser in installed where !scanning.contains(browser.id) && !checking.contains(browser.id)
    {
      guard
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.id).first,
        let queue = workers[browser.id]
      else {
        access[browser.id] = .notRunning
        continue
      }
      guard let page = Bundle.main.url(forResource: "Blocked", withExtension: "html") else {
        access[browser.id] = .failed(-43)
        continue
      }
      scanning.insert(browser.id)
      let pid = app.processIdentifier
      let launchDate = app.launchDate
      let policy = policy
      queue.async { [weak self] in
        var result = browserPermission(pid: pid, prompt: false)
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
            case -1743: result = .denied
            case -600: result = .notRunning
            default: result = .failed(code)
            }
          }
        }
        let finalResult = result
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.scanning.remove(browser.id)
          if !self.checking.contains(browser.id) { self.access[browser.id] = finalResult }
        }
      }
    }
  }
}
