import CFNetwork
import Foundation

enum WebRequestHostParser {
  static func parse(_ data: Data) -> TLSClientHelloParseResult {
    guard let first = data.first else { return .needMoreData(1) }
    if first == 22 {
      return TLSClientHelloParser.parse(data)
    }

    let terminator = Data("\r\n\r\n".utf8)
    guard let end = data.range(of: terminator)?.upperBound else {
      return data.count < TLSClientHelloParser.maximumByteCount
        ? .needMoreData(data.count + 1) : .notClientHello
    }
    let header = Data(data[..<end])
    guard header.count <= TLSClientHelloParser.maximumByteCount,
      let lineEnd = header.range(of: Data("\r\n".utf8))?.lowerBound,
      let line = String(data: header[..<lineEnd], encoding: .utf8)
    else { return .notClientHello }

    let parts = line.split(separator: " ", omittingEmptySubsequences: false)
    let message = CFHTTPMessageCreateEmpty(nil, true).takeRetainedValue()
    guard parts.count == 3, !parts[0].isEmpty,
      parts[2] == "HTTP/1.0" || parts[2] == "HTTP/1.1",
      header.withUnsafeBytes({ bytes in
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
        return CFHTTPMessageAppendBytes(message, base, header.count)
      }), CFHTTPMessageIsHeaderComplete(message)
    else { return .notClientHello }

    let target = String(parts[1])
    let authority: String?
    if target.hasPrefix("/") {
      authority =
        CFHTTPMessageCopyHeaderFieldValue(message, "Host" as CFString)?
        .takeRetainedValue() as String?
    } else if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://")
    {
      guard let components = URLComponents(string: target), components.user == nil,
        components.password == nil, let host = components.host
      else { return .notClientHello }
      return validHostname(host).map { .hostname($0) } ?? .notClientHello
    } else {
      return .notClientHello
    }

    guard let authority, let components = URLComponents(string: "http://\(authority)"),
      components.user == nil, components.password == nil, components.path.isEmpty,
      components.query == nil, components.fragment == nil, let host = components.host
    else { return .notClientHello }
    return validHostname(host).map { .hostname($0) } ?? .notClientHello
  }

  private static func validHostname(_ hostname: String) -> String? {
    var host = hostname.lowercased()
    while host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty, host.utf8.count <= 253 else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    guard
      labels.allSatisfy({ label in
        !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
          && label.unicodeScalars.allSatisfy { allowed.contains($0) }
      })
    else { return nil }
    return host
  }
}
