import Foundation

public struct YouTubeVideoEntry: Equatable, Identifiable, Sendable {
  public let id: String
  public let title: String
  public let channel: String
  public let durationSeconds: Int?
  public let viewCount: Int?
  public let thumbnailURL: URL

  public init(id: String, title: String, channel: String, durationSeconds: Int?, viewCount: Int?, thumbnailURL: URL) {
    self.id = id
    self.title = title
    self.channel = channel
    self.durationSeconds = durationSeconds
    self.viewCount = viewCount
    self.thumbnailURL = thumbnailURL
  }

  public var formattedSubtitle: String {
    var parts: [String] = []
    if let sec = durationSeconds, sec > 0 { parts.append(YouTubeCatalog.formatDuration(sec)) }
    if let views = viewCount, views > 0 { parts.append(YouTubeCatalog.formatViews(views)) }
    if !channel.isEmpty { parts.append(channel) }
    return parts.joined(separator: " · ")
  }
}

public enum YouTubeChannelFeed: String, CaseIterable, Sendable {
  case home = "home"
  case subscriptions = "subscriptions"
  case featured = "featured"
  case hdr4k = "4khdr"
  case tech = "tech"
  case gaming = "gaming"
  case music = "music"
  case trailers = "trailers"

  public var title: String {
    switch self {
    case .home: "账号推荐"
    case .subscriptions: "我的订阅"
    case .featured: "精选 4K"
    case .hdr4k: "4K HDR"
    case .tech: "科技评测"
    case .gaming: "游戏实况"
    case .music: "音乐现场"
    case .trailers: "电影预告"
    }
  }

  public var symbol: String {
    switch self {
    case .home: "person.crop.circle.badge.checkmark"
    case .subscriptions: "bell.badge"
    case .featured: "sparkles"
    case .hdr4k: "4k.tv"
    case .tech: "cpu"
    case .gaming: "gamecontroller"
    case .music: "music.note"
    case .trailers: "film"
    }
  }

  public var requiresAccount: Bool {
    self == .home || self == .subscriptions
  }

  public var searchQuery: String {
    switch self {
    case .home, .featured: "4K HDR 纪录片 科技 电影 精选"
    case .subscriptions: "4K HDR documentary Apple cinema 2026"
    case .hdr4k: "4K HDR documentary Apple cinema 2026"
    case .tech: "苹果 Mac 评测 4K review"
    case .gaming: "塞尔达 GTA6 Switch 2 4K 实机"
    case .music: "4K 演唱会 Live 现场"
    case .trailers: "2026 电影预告 4K 官方"
    }
  }
}

public enum YouTubeCatalog {
  public static func isValidVideoID(_ id: String) -> Bool {
    guard id.count == 11 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    return id.unicodeScalars.allSatisfy { allowed.contains($0) }
  }

  public static func watchURL(for videoID: String) -> URL? {
    guard isValidVideoID(videoID) else { return nil }
    return URL(string: "https://www.youtube.com/watch?v=\(videoID)")
  }

  public static func formatDuration(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    let h = clamped / 3600
    let m = (clamped % 3600) / 60
    let s = clamped % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
  }

  public static func formatViews(_ count: Int) -> String {
    if count >= 100_000_000 { return String(format: "%.1f 亿次观看", Double(count) / 100_000_000) }
    if count >= 10_000 { return String(format: "%.1f 万次观看", Double(count) / 10_000) }
    return "\(count) 次观看"
  }

  public static func searchArguments(query: String, limit: Int = 20, proxy: String? = nil, nodePath: String? = nil) -> [String] {
    let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let bounded = max(1, min(limit, 30))
    var args: [String] = []
    if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
    if let nodePath, !nodePath.isEmpty { args += ["--js-runtimes", "node:\(nodePath)"] }
    args += ["--flat-playlist", "--no-warnings", "-J", "--", "ytsearch\(bounded):\(clean)"]
    return args
  }

  public static func resolveArguments(videoID: String, proxy: String? = nil, nodePath: String? = nil) -> [String]? {
    guard let url = watchURL(for: videoID) else { return nil }
    var args: [String] = []
    if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
    if let nodePath, !nodePath.isEmpty { args += ["--js-runtimes", "node:\(nodePath)"] }
    // Prefer single progressive/HLS stream first for instant AVPlayer playback; fallback to bestvideo+bestaudio
    args += [
      "--no-warnings",
      "-f", "best[protocol*=m3u8][height<=2160]/best[ext=mp4]/bestvideo[height<=2160][vcodec^=avc1]+bestaudio[ext=m4a]/best",
      "-g",
      "--",
      url.absoluteString,
    ]
    return args
  }

  public static func parsePlaybackURLJSON(_ data: Data) throws -> URL? {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let formats = (obj["formats"] as? [[String: Any]]) ?? []

    // 1. Prefer Apple HLS master manifest_url (gives AVPlayer adaptive 1080p/4K video + audio natively)
    var bestManifestURL: URL?
    var bestManifestHeight = -1
    for f in formats {
      let proto = (f["protocol"] as? String)?.lowercased() ?? ""
      guard proto.contains("m3u8"),
            let raw = f["manifest_url"] as? String, !raw.isEmpty,
            let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
      let height = (f["height"] as? NSNumber)?.intValue ?? 0
      if height > bestManifestHeight {
        bestManifestHeight = height
        bestManifestURL = url
      }
    }
    if let bestManifestURL { return bestManifestURL }

    // 2. Fallback to highest-resolution progressive MP4 with both video and audio
    var bestMuxedURL: URL?
    var bestMuxedHeight = -1
    for f in formats {
      let vcodec = (f["vcodec"] as? String)?.lowercased() ?? "none"
      let acodec = (f["acodec"] as? String)?.lowercased() ?? "none"
      guard vcodec != "none", acodec != "none",
            let raw = f["url"] as? String, !raw.isEmpty,
            let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
      let height = (f["height"] as? NSNumber)?.intValue ?? 0
      let isMP4 = ((f["ext"] as? String)?.lowercased() == "mp4") ? 1 : 0
      let score = height * 10 + isMP4
      if score > bestMuxedHeight {
        bestMuxedHeight = score
        bestMuxedURL = url
      }
    }
    if let bestMuxedURL { return bestMuxedURL }

    // 3. Top-level direct URL fallback
    if let raw = obj["url"] as? String, let url = URL(string: raw),
       let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
      return url
    }
    return nil
  }

  public static func parseSearchJSON(_ data: Data) throws -> [YouTubeVideoEntry] {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawEntries = obj["entries"] as? [[String: Any]] else {
      return []
    }
    var seen = Set<String>()
    var results: [YouTubeVideoEntry] = []
    for entry in rawEntries {
      guard let id = entry["id"] as? String, isValidVideoID(id),
            let title = entry["title"] as? String, !title.isEmpty,
            seen.insert(id).inserted else { continue }
      let channel = (entry["channel"] as? String) ?? (entry["uploader"] as? String) ?? ""
      let dur = (entry["duration"] as? NSNumber)?.intValue
      let views = (entry["view_count"] as? NSNumber)?.intValue
      var thumbURL = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")!
      if let thumbs = entry["thumbnails"] as? [[String: Any]],
         let best = thumbs.last(where: { ($0["url"] as? String)?.hasPrefix("https://") == true }),
         let urlStr = best["url"] as? String,
         let parsed = URL(string: urlStr) {
        thumbURL = parsed
      }
      results.append(YouTubeVideoEntry(id: id, title: title, channel: channel, durationSeconds: dur, viewCount: views, thumbnailURL: thumbURL))
    }
    return results
  }

  /// Extracts videos directly from YouTube web page HTML (`var ytInitialData = {...};`)
  /// — supports both personalized Home recommendations (`https://www.youtube.com/`) and Subscriptions.
  public static func parseWebInitialDataHTML(_ html: String, limit: Int = 36) -> [YouTubeVideoEntry] {
    let markers = ["var ytInitialData = ", "window[\"ytInitialData\"] = ", "ytInitialData = "]
    var jsonSubstring: Substring?
    for marker in markers {
      if let range = html.range(of: marker) {
        let after = html[range.upperBound...]
        if let end = after.range(of: ";</script>") {
          jsonSubstring = after[..<end.lowerBound]
          break
        }
      }
    }
    guard let raw = jsonSubstring,
          let data = String(raw).data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) else {
      return []
    }
    var seen = Set<String>()
    var results: [YouTubeVideoEntry] = []

    func plainText(_ obj: Any?) -> String {
      if let s = obj as? String { return s }
      guard let dict = obj as? [String: Any] else { return "" }
      if let simple = dict["simpleText"] as? String { return simple }
      if let runs = dict["runs"] as? [[String: Any]] {
        return runs.compactMap { $0["text"] as? String }.joined()
      }
      if let content = dict["content"] as? String { return content }
      return ""
    }

    func parseDurationText(_ text: String) -> Int? {
      let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Int($0) }
      if parts.count == 2 { return parts[0] * 60 + parts[1] }
      if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
      return nil
    }

    func visit(_ node: Any) {
      guard results.count < limit else { return }
      if let arr = node as? [Any] {
        for item in arr { visit(item) }
        return
      }
      guard let dict = node as? [String: Any] else { return }

      if let vr = (dict["videoRenderer"] as? [String: Any]) ?? (dict["gridVideoRenderer"] as? [String: Any]) {
        if let id = vr["videoId"] as? String, isValidVideoID(id), seen.insert(id).inserted {
          let title = plainText(vr["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
          if !title.isEmpty {
            let channel = plainText(vr["ownerText"]).isEmpty ? plainText(vr["shortBylineText"]) : plainText(vr["ownerText"])
            let dur = parseDurationText(plainText(vr["lengthText"]))
            var thumb = URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg")!
            if let thDict = vr["thumbnail"] as? [String: Any],
               let thumbs = thDict["thumbnails"] as? [[String: Any]],
               let best = thumbs.last(where: { ($0["url"] as? String)?.hasPrefix("https://") == true }),
               let urlStr = best["url"] as? String,
               let parsed = URL(string: urlStr) {
              thumb = parsed
            }
            results.append(YouTubeVideoEntry(id: id, title: title, channel: channel, durationSeconds: dur, viewCount: nil, thumbnailURL: thumb))
          }
        }
      } else if let lockup = dict["lockupViewModel"] as? [String: Any],
                let id = lockup["contentId"] as? String, isValidVideoID(id), seen.insert(id).inserted {
        let meta = (lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
        let title = plainText(meta?["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
          var channel = ""
          if let rows = ((meta?["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]],
             let firstRow = rows.first,
             let parts = firstRow["metadataParts"] as? [[String: Any]],
             let firstPart = parts.first {
            channel = plainText(firstPart["text"])
          }
          let thumb = URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg")!
          results.append(YouTubeVideoEntry(id: id, title: title, channel: channel, durationSeconds: nil, viewCount: nil, thumbnailURL: thumb))
        }
      }

      for (_, value) in dict {
        visit(value)
      }
    }

    visit(root)
    return results
  }
}
