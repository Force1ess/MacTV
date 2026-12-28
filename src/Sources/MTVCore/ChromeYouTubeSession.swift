import Foundation

public struct ChromeYouTubeSessionImport: Decodable {
  let schema: Int
  let provider: String
  let cookies: [Cookie]

  struct Cookie: Decodable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let hostOnly: Bool
    let expirationDate: Double?
  }

  public static let allowedCookieNames: Set<String> = [
    "SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID",
    "SID", "__Secure-3PSID", "__Secure-1PSID",
    "HSID", "SSID", "APISID", "LOGIN_INFO", "PREF", "SOCS",
    "CONSENT", "VISITOR_INFO1_LIVE", "SIDCC", "__Secure-1PSIDCC", "__Secure-3PSIDCC",
    "__Secure-1PSIDTS", "__Secure-3PSIDTS",
  ]

  public static let requiredAuthNames: Set<String> = [
    "SAPISID", "__Secure-3PAPISID", "SID", "__Secure-3PSID", "LOGIN_INFO",
  ]

  public func session(now: Double = Date().timeIntervalSince1970) throws -> PluginSession {
    guard schema == 1, provider == "mtv.youtube", (1...32).contains(cookies.count) else {
      throw MTVError.message("YouTube 登录导入格式无效")
    }
    var selected: [String: String] = [:]
    var expiries: [Double] = []
    for cookie in cookies {
      let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
      guard Self.allowedCookieNames.contains(cookie.name),
            domain == "youtube.com" || domain == "www.youtube.com",
            cookie.path == "/",
            !cookie.value.isEmpty,
            cookie.value.utf8.count <= 8192,
            cookie.value.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 && $0 != ";" }) else {
        continue
      }
      if let expiry = cookie.expirationDate {
        guard expiry.isFinite, expiry > now else { continue }
        expiries.append(expiry)
      }
      selected[cookie.name] = cookie.value
    }
    guard selected.keys.contains(where: { Self.requiredAuthNames.contains($0) }) else {
      throw MTVError.message("这份 Chrome 资料没有有效的 YouTube 登录，请先在 Chrome 登录 YouTube")
    }
    let header = selected.keys.sorted().map { "\($0)=\(selected[$0]!)" }.joined(separator: "; ")
    guard header.utf8.count <= 24000 else { throw MTVError.message("YouTube 登录超出导入上限") }
    return PluginSession(
      pluginID: "mtv.youtube",
      domains: ["www.youtube.com", "youtube.com"],
      cookie: header,
      expiresAt: expiries.min()
    )
  }
}

public enum YouTubeCookieFormatter {
  /// Exports a PluginSession cookie header to Netscape cookies.txt format for yt-dlp.
  public static func netscapeText(from cookieHeader: String, expiry: Int = Int(Date().timeIntervalSince1970) + 86400 * 30) -> String {
    var lines = ["# Netscape HTTP Cookie File"]
    for pair in cookieHeader.split(separator: ";") {
      let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let eq = trimmed.firstIndex(of: "=") else { continue }
      let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
      let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, !val.isEmpty else { continue }
      let secure = name.hasPrefix("__Secure-") ? "TRUE" : "FALSE"
      lines.append(".youtube.com\tTRUE\t/\t\(secure)\t\(expiry)\t\(name)\t\(val)")
    }
    return lines.joined(separator: "\n") + "\n"
  }
}
