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
import Carbon
import Foundation

let browserBackgroundSendOptions: NSAppleEventDescriptor.SendOptions = [
  .waitForReply, .neverInteract, .init(rawValue: UInt(kAEDoNotPromptForUserConsent)),
]

struct SupportedBrowser: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  var windowClass = "cwin"
  var tabClass = "CrTb"
  var urlProperty = "URL "

  static let all: [SupportedBrowser] = [
    .init(id: "com.apple.Safari", name: "Safari", tabClass: "bTab", urlProperty: "pURL"),
    .init(id: "com.google.Chrome", name: "Google Chrome"),
    .init(id: "company.thebrowser.dia", name: "Dia", tabClass: "DiaT"),
    .init(id: "company.thebrowser.Browser", name: "Arc", windowClass: "WiND", tabClass: "tAbB"),
    .init(id: "com.brave.Browser", name: "Brave"),
    .init(id: "com.microsoft.edgemac", name: "Microsoft Edge"),
    .init(id: "com.operasoftware.Opera", name: "Opera"),
    .init(id: "net.imput.helium", name: "Helium"),
  ]
}

final class BrowserTabPolicy: @unchecked Sendable {
  private let lock = NSLock()
  private var rules = FilterRules.disabled

  func update(_ rules: FilterRules) {
    lock.lock()
    defer { lock.unlock() }
    self.rules = rules
  }

  var isEnabled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return rules.isEnabled
  }

  func blockedHost(in address: String) -> String? {
    guard let url = URL(string: address),
      let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = url.host
    else { return nil }
    lock.lock()
    defer { lock.unlock() }
    return rules.isEnabled && rules.shouldBlock(host) ? host : nil
  }

  static func blockedPageURL(base: URL, host: String) -> URL? {
    var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
    components?.fragment = host
    return components?.url
  }
}

protocol BrowserTransport {
  associatedtype Reference
  func windows(_ browser: SupportedBrowser) throws -> [Reference]
  func tabs(_ browser: SupportedBrowser, window: Reference) throws -> [Reference]
  func address(_ browser: SupportedBrowser, tab: Reference) throws -> String?
  func prepareWrite(_ browser: SupportedBrowser) throws
  func setAddress(_ address: String, browser: SupportedBrowser, tab: Reference) throws
}

func sweep<T: BrowserTransport>(
  browser: SupportedBrowser, transport: T, policy: BrowserTabPolicy, page: URL
) throws {
  var firstFailure: Error?
  func record(_ error: Error) throws {
    let code = (error as NSError).code
    if code == -1744 || code == -1743 || code == -600 || code == -609 { throw error }
    if code != -1728 && firstFailure == nil { firstFailure = error }
  }

  for window in try transport.windows(browser) {
    guard policy.isEnabled else { break }
    do {
      let tabs = try transport.tabs(browser, window: window)
      for tab in tabs {
        guard policy.isEnabled else { break }
        do {
          guard let original = try transport.address(browser, tab: tab),
            policy.blockedHost(in: original) != nil
          else { continue }
          try transport.prepareWrite(browser)
          guard let current = try transport.address(browser, tab: tab), current == original,
            let host = policy.blockedHost(in: current),
            let destination = BrowserTabPolicy.blockedPageURL(base: page, host: host)
          else { continue }
          try transport.setAddress(destination.absoluteString, browser: browser, tab: tab)
        } catch {
          try record(error)
        }
      }
    } catch {
      try record(error)
    }
  }
  if let firstFailure { throw firstFailure }
}
