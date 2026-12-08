import CFNetwork
import Foundation

enum WebRequestHostParser {
  static func parse(_ data: Data) -> TLSClientHelloParseResult {
    guard let first = data.first else { return .needMoreData(1) }
    if first == 22 {
      return TLSClientHelloParser.parse(data)
    }

    let methodCharacters = CharacterSet(
      charactersIn: "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    let methodPrefix = data.prefix { $0 != 32 }
    guard methodPrefix.allSatisfy({ methodCharacters.contains(UnicodeScalar($0)) }) else {
      return .notClientHello
    }

    let lineBreak = Data("\r\n".utf8)
    guard let lineEnd = data.range(of: lineBreak)?.lowerBound else {
      return data.count < TLSClientHelloParser.maximumByteCount
        ? .needMoreData(data.count + 1) : .notClientHello
    }
    guard let line = String(data: data[..<lineEnd], encoding: .utf8) else {
      return .notClientHello
    }
    let parts = line.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, !parts[0].isEmpty,
      !parts[1].isEmpty, parts[2] == "HTTP/1.0" || parts[2] == "HTTP/1.1"
    else { return .notClientHello }

    let target = String(parts[1])
    let targetHost: String?
    if parts[0] == "CONNECT" {
      guard let components = URLComponents(string: "http://\(target)"),
        components.user == nil, components.password == nil, components.path.isEmpty,
        components.query == nil, components.fragment == nil,
        let port = components.port, (0...65535).contains(port),
        let host = components.url?.host(percentEncoded: true),
        let validHost = FilterRules.normalize(host)
      else { return .notClientHello }
      targetHost = validHost
    } else if target.hasPrefix("/") || (parts[0] == "OPTIONS" && target == "*") {
      targetHost = nil
    } else if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://")
    {
      guard let components = URLComponents(string: target), components.user == nil,
        components.password == nil, let host = components.url?.host(percentEncoded: true),
        let validHost = FilterRules.normalize(host)
      else { return .notClientHello }
      targetHost = validHost
    } else {
      return .notClientHello
    }

    let terminator = Data("\r\n\r\n".utf8)
    guard let end = data.range(of: terminator)?.upperBound else {
      return data.count < TLSClientHelloParser.maximumByteCount
        ? .needMoreData(data.count + 1) : .notClientHello
    }
    let header = Data(data[..<end])
    guard header.count <= TLSClientHelloParser.maximumByteCount else { return .notClientHello }
    let message = CFHTTPMessageCreateEmpty(nil, true).takeRetainedValue()
    guard
      header.withUnsafeBytes({ bytes in
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
        return CFHTTPMessageAppendBytes(message, base, header.count)
      }), CFHTTPMessageIsHeaderComplete(message)
    else { return .notClientHello }

    if let targetHost { return .hostname(targetHost) }
    let authority =
      CFHTTPMessageCopyHeaderFieldValue(message, "Host" as CFString)?
      .takeRetainedValue() as String?
    guard let authority, let components = URLComponents(string: "http://\(authority)"),
      components.user == nil, components.password == nil, components.path.isEmpty,
      components.query == nil, components.fragment == nil,
      let host = components.url?.host(percentEncoded: true),
      let normalizedHost = FilterRules.normalize(host)
    else { return .notClientHello }
    return .hostname(normalizedHost)
  }
}
