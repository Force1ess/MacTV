import Foundation
import os

/// Process-local cache for Bilibili's public device identifiers (buvid3/buvid4)
/// fetched from the official read-only /x/frontend/finger/spi endpoint.
/// Never persisted to disk or logged; only attached to api.bilibili.com requests
/// when the session cookie does not already include buvid3.
public final class BilibiliDeviceIdentity: @unchecked Sendable {
  public static let shared = BilibiliDeviceIdentity()

  private struct State: Sendable {
    var buvid3: String?
    var buvid4: String?
    var lastAttempt: Date?
  }

  private let lock = OSAllocatedUnfairLock<State>(initialState: State())
  private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

  public init() {}

  public func setForTesting(buvid3: String?, buvid4: String?) {
    lock.withLock {
      $0.buvid3 = buvid3
      $0.buvid4 = buvid4
      $0.lastAttempt = Date()
    }
  }

  public func resetForTesting() {
    lock.withLock { $0 = State() }
  }

  public func augmentedCookie(_ existing: String?, for url: URL) -> String? {
    guard url.scheme?.lowercased() == "https",
      url.host?.lowercased() == "api.bilibili.com"
    else { return existing }
    let snapshot = lock.withLock { $0 }
    guard let b3 = snapshot.buvid3, Self.isValidToken(b3) else { return existing }
    let current = existing ?? ""
    let hasB3 = current.split(separator: ";").contains {
      $0.trimmingCharacters(in: .whitespaces).hasPrefix("buvid3=")
    }
    if hasB3 { return existing }
    var additions = ["buvid3=\(b3)"]
    if let b4 = snapshot.buvid4, Self.isValidToken(b4),
      !current.split(separator: ";").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("buvid4=") }) {
      additions.append("buvid4=\(b4)")
    }
    let suffix = additions.joined(separator: "; ")
    return current.isEmpty ? suffix : current + "; " + suffix
  }

  public func warmUpIfNeeded() async {
    let shouldFetch = lock.withLock { state -> Bool in
      if state.buvid3 != nil { return false }
      if let last = state.lastAttempt, Date().timeIntervalSince(last) < 300 { return false }
      state.lastAttempt = Date()
      return true
    }
    guard shouldFetch, let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi") else { return }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpCookieStorage = nil
    cfg.urlCredentialStorage = nil
    cfg.timeoutIntervalForRequest = 8
    cfg.timeoutIntervalForResource = 10
    let session = URLSession(configuration: cfg)
    defer { session.invalidateAndCancel() }
    var req = URLRequest(url: url)
    req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
    struct SPI: Decodable {
      struct Payload: Decodable { let b_3: String?; let b_4: String? }
      let code: Int
      let data: Payload?
    }
    guard let (data, response) = try? await session.data(for: req),
      (response as? HTTPURLResponse)?.statusCode == 200,
      data.count <= 65_536,
      let decoded = try? JSONDecoder().decode(SPI.self, from: data),
      decoded.code == 0,
      let b3 = decoded.data?.b_3, Self.isValidToken(b3)
    else { return }
    let b4 = decoded.data?.b_4.flatMap { Self.isValidToken($0) ? $0 : nil }
    lock.withLock {
      $0.buvid3 = b3
      $0.buvid4 = b4
    }
  }

  private static func isValidToken(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256
      && value.unicodeScalars.allSatisfy { $0.value > 32 && $0.value < 127 && $0.value != 59 }
  }
}
