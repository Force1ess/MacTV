import Foundation
import Security

public enum PhoneCompanionRoute: Equatable, Sendable {
  case bilibiliLookup(String)
  case search(String)
}

public enum PhoneCompanionInputRouter {
  public static func route(_ raw: String) -> PhoneCompanionRoute? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if let bv = firstMatch(#"(?i)\bBV[0-9A-Za-z]{10}\b"#, in: text) {
      return .bilibiliLookup(bv)
    }
    if text.range(of: #"(?i)https?://(?:www\.|m\.)?bilibili\.com/video/"#, options: .regularExpression) != nil
      || text.range(of: #"(?i)https?://b23\.tv/[0-9A-Za-z]+"#, options: .regularExpression) != nil {
      if let url = firstMatch(#"https?://[^\s]+"#, in: text) {
        return .bilibiliLookup(url)
      }
      return .bilibiliLookup(text)
    }
    if let av = firstMatch(#"(?i)^av\d{1,12}$"#, in: text) {
      return .bilibiliLookup(av)
    }
    return .search(text)
  }

  private static func firstMatch(_ pattern: String, in text: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(match.range, in: text)
    else { return nil }
    return String(text[range])
  }
}

public struct PhoneCompanionAuthStore {
  public static let pinKey = "mtv.companion.pin.v1"
  public static let tokensKey = "mtv.companion.tokens.v1"
  public static let maxPairedDevices = 16

  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public var currentPin: String {
    if let existing = defaults.string(forKey: Self.pinKey),
      existing.range(of: #"^\d{4}$"#, options: .regularExpression) != nil {
      return existing
    }
    return regeneratePin()
  }

  @discardableResult
  public func regeneratePin() -> String {
    var value: UInt32 = 0
    _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
    let pin = String(format: "%04u", value % 10_000)
    defaults.set(pin, forKey: Self.pinKey)
    return pin
  }

  public var pairedCount: Int {
    (defaults.stringArray(forKey: Self.tokensKey) ?? []).count
  }

  public func issueToken(forPin supplied: String) -> String? {
    let trimmed = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
    guard constantTimeEquals(trimmed, currentPin) else { return nil }
    var bytes = [UInt8](repeating: 0, count: 24)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
    let token = Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    var tokens = defaults.stringArray(forKey: Self.tokensKey) ?? []
    tokens.append(token)
    if tokens.count > Self.maxPairedDevices {
      tokens = Array(tokens.suffix(Self.maxPairedDevices))
    }
    defaults.set(tokens, forKey: Self.tokensKey)
    return token
  }

  public func isAuthorized(token: String?) -> Bool {
    guard let token, token.count >= 24, token.count <= 128 else { return false }
    let tokens = defaults.stringArray(forKey: Self.tokensKey) ?? []
    return tokens.contains { constantTimeEquals($0, token) }
  }

  public func revokeAll() {
    defaults.removeObject(forKey: Self.tokensKey)
  }

  private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8), b = Array(rhs.utf8)
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[i] ^ b[i] }
    return diff == 0
  }
}

public struct PhoneCompanionHTTPRequest: Equatable, Sendable {
  public let method: String
  public let path: String
  public let query: [String: String]
  public let headers: [String: String]
  public let body: Data

  public var bearerToken: String? {
    guard let raw = headers["authorization"] else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    guard trimmed.lowercased().hasPrefix("bearer ") else { return nil }
    return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
  }
}

public enum PhoneCompanionHTTP {
  public static let maxRequestBytes = 65_536

  public static func parse(_ data: Data) -> PhoneCompanionHTTPRequest? {
    guard data.count <= maxRequestBytes else { return nil }
    let separator = Data("\r\n\r\n".utf8)
    guard let headerRange = data.range(of: separator),
      let head = String(data: data[..<headerRange.lowerBound], encoding: .utf8)
    else { return nil }
    let lines = head.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ", maxSplits: 2)
    guard parts.count >= 2 else { return nil }
    let method = String(parts[0]).uppercased()
    let rawTarget = String(parts[1])
    let components = URLComponents(string: "http://localhost" + (rawTarget.hasPrefix("/") ? rawTarget : "/" + rawTarget))
    let path = components?.path ?? "/"
    var query: [String: String] = [:]
    for item in components?.queryItems ?? [] {
      if let value = item.value { query[item.name] = value }
    }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      if !key.isEmpty { headers[key] = value }
    }
    let body = Data(data[headerRange.upperBound...])
    if let contentLength = headers["content-length"].flatMap(Int.init), body.count < contentLength {
      return nil
    }
    return PhoneCompanionHTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
  }

  public static func response(
    status: Int = 200,
    reason: String = "OK",
    contentType: String,
    body: Data,
    extraHeaders: [String: String] = [:]
  ) -> Data {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    head += "Content-Type: \(contentType)\r\n"
    head += "Content-Length: \(body.count)\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "Connection: close\r\n"
    for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
      head += "\(k): \(v)\r\n"
    }
    head += "\r\n"
    var result = Data(head.utf8)
    result.append(body)
    return result
  }

  public static func json(_ object: Any, status: Int = 200, reason: String = "OK") -> Data {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
    return response(status: status, reason: reason, contentType: "application/json; charset=utf-8", body: data)
  }
}
