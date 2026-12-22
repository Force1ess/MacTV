import Foundation
import Security

private final class PassportRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public actor BilibiliSessionRenewal {
  public static let shared = BilibiliSessionRenewal()
  private var active: [UUID: Task<Void, Never>] = [:]
  private var nextCheck: [UUID: Date] = [:]

  public func check(_ original: PluginSession) async {
    guard original.pluginID == "mtv.bilibili", original.domains == ["api.bilibili.com"],
      original.refreshToken != nil, let id = original.authIdentity else { return }
    if let task = active[id] { await task.value; return }
    guard nextCheck[id, default: .distantPast] <= Date() else { return }
    let task = Task {
      do {
        try await Self.renew(original)
        nextCheck[id] = Date().addingTimeInterval(6 * 3600)
      } catch {
        nextCheck[id] = Date().addingTimeInterval(300)
      }
    }
    active[id] = task
    await task.value
    active[id] = nil
  }

  static func renew(_ original: PluginSession, store: PluginSessionStore = PluginSessionStore(),
    configuration: URLSessionConfiguration = .ephemeral) async throws {
    guard let token = original.refreshToken else { return }
    let cfg = configuration
    cfg.httpCookieStorage = nil; cfg.urlCredentialStorage = nil; cfg.timeoutIntervalForResource = 12
    let client = URLSession(configuration: cfg, delegate: PassportRedirects(), delegateQueue: nil)
    defer { client.invalidateAndCancel() }
    func request(_ url: URL, session: PluginSession, form: [String: String]? = nil) async throws -> (Data, HTTPURLResponse) {
      var req = URLRequest(url: url)
      req.setValue(session.cookie, forHTTPHeaderField: "Cookie")
      req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
      if let form {
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpMethod = "POST"
        req.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      }
      let (data, response) = try await client.data(for: req)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 2_000_000 else { throw URLError(.badServerResponse) }
      return (data,http)
    }
    func payload(_ data: Data) throws -> [String:Any] {
      guard let json = try JSONSerialization.jsonObject(with: data) as? [String:Any],
        json["code"] as? Int == 0 else { throw URLError(.badServerResponse) }
      return json["data"] as? [String:Any] ?? [:]
    }
    func cookies(_ session: PluginSession) -> [String:String] {
      var values = [String:String]()
      for part in session.cookie.components(separatedBy: "; ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
      }
      return values
    }
    let passport = URL(string: "https://passport.bilibili.com/x/passport-login/web/")!
    func confirm(_ session: PluginSession, old: String) async throws {
      guard let csrf = cookies(session)["bili_jct"] else { throw URLError(.userAuthenticationRequired) }
      let (data,_) = try await request(passport.appendingPathComponent("confirm/refresh"), session: session,
        form: ["csrf":csrf,"refresh_token":old])
      _ = try payload(data)
      var done = session; done.pendingConfirmation = nil
      _ = try store.replace(session, with: done)
    }
    if let old = original.pendingConfirmation { try await confirm(original, old: old); return }
    let (info,_) = try await request(passport.appendingPathComponent("cookie/info"), session: original)
    let state = try payload(info)
    guard let needed = state["refresh"] as? Bool else { throw URLError(.cannotParseResponse) }
    guard needed else { return }
    guard let timestamp = state["timestamp"] as? Int64, let csrf = cookies(original)["bili_jct"] else { throw URLError(.cannotParseResponse) }
    let path = try correspondPath(timestamp)
    let (html,_) = try await request(URL(string: "https://www.bilibili.com/correspond/1/")!.appendingPathComponent(path), session: original)
    let page = String(decoding: html, as: UTF8.self)
    let pattern = #"<div\s+id=["']1-name["']\s*>\s*([A-Za-z0-9_-]+)\s*</div>"#
    let regex = try NSRegularExpression(pattern: pattern)
    guard let match = regex.firstMatch(in: page, range: NSRange(page.startIndex...,in:page)),
      let range = Range(match.range(at:1),in:page) else { throw URLError(.cannotParseResponse) }
    let (data,http) = try await request(passport.appendingPathComponent("cookie/refresh"), session: original,
      form: ["csrf":csrf,"refresh_csrf":String(page[range]),"source":"main_web","refresh_token":token])
    guard let newToken = try payload(data)["refresh_token"] as? String, !newToken.isEmpty else { throw URLError(.cannotParseResponse) }
    let headers = http.allHeaderFields.reduce(into:[String:String]()) { if let key = $1.key as? String, let value = $1.value as? String { $0[key] = value } }
    var values = cookies(original), expiry = original.cookieExpiries ?? [:], updated = Set<String>()
    for c in HTTPCookie.cookies(withResponseHeaderFields: headers, for: passport) where
      ["SESSDATA","bili_jct","DedeUserID","DedeUserID__ckMd5"].contains(c.name)
      && c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "bilibili.com" && c.path == "/" {
      guard !c.value.isEmpty, c.value.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 59 }) else { throw URLError(.cannotParseResponse) }
      values[c.name] = c.value; expiry[c.name] = c.expiresDate?.timeIntervalSince1970; updated.insert(c.name)
    }
    guard updated.isSuperset(of:["SESSDATA","bili_jct"]) else { throw URLError(.cannotParseResponse) }
    var refreshed = PluginSession(pluginID:original.pluginID,domains:original.domains,
      cookie: values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator:"; "),
      expiresAt:expiry["SESSDATA"],cookieExpiries:expiry,authIdentity:original.authIdentity)
    refreshed.refreshToken = newToken; refreshed.pendingConfirmation = token
    if try store.replace(original, with: refreshed) { try await confirm(refreshed, old: token) }
  }

  static func correspondPath(_ timestamp: Int64) throws -> String {
    // PKCS#1 public key from the Bilibili web refresh protocol.
    let der = Data(base64Encoded: "MIGJAoGBAMuB3Y4CRwZW2gTdOFRERuKjQSBRz+mtxqMwpe+QIoUJaElglwuRwzYMopxJ4WkP+PoGjLnfxhedHpWFy5Qk6EfbHvWfM+N91NyozPt2Me6bSpJkDQDIIEMAFSoKt82AKInTRFrsaZGP5gIrU0kS57CVvjQk2tG6gRRelptTMYHxAgMBAAE=")
    guard let der, let key = SecKeyCreateWithData(der as CFData,[kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic] as CFDictionary,nil),
      let cipher = SecKeyCreateEncryptedData(key,.rsaEncryptionOAEPSHA256,Data("refresh_\(timestamp)".utf8) as CFData,nil) as Data? else { throw URLError(.cannotParseResponse) }
    return cipher.map { String(format:"%02x",$0) }.joined()
  }
}
