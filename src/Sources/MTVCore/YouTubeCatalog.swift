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

public struct YouTubeResolvedStreams: Sendable {
  public let selectedURL: URL
  public let selectedHeight: Int
  public let selectedTitle: String
  public let options: [PlaybackQualityOption]
  public let urlByHeight: [Int: URL]

  public init(selectedURL: URL, selectedHeight: Int, selectedTitle: String, options: [PlaybackQualityOption], urlByHeight: [Int: URL]) {
    self.selectedURL = selectedURL
    self.selectedHeight = selectedHeight
    self.selectedTitle = selectedTitle
    self.options = options
    self.urlByHeight = urlByHeight
  }
}

/// Strictly aligned with the native YouTube TV App navigation tabs.
public enum YouTubeChannelFeed: String, CaseIterable, Sendable {
  case home = "home"
  case subscriptions = "subscriptions"
  case trending = "trending"
  case music = "music"
  case gaming = "gaming"
  case news = "news"
  case movies = "movies"

  public var title: String {
    switch self {
    case .home: "推荐"
    case .subscriptions: "订阅"
    case .trending: "热门"
    case .music: "音乐"
    case .gaming: "游戏"
    case .news: "新闻"
    case .movies: "电影"
    }
  }

  public var symbol: String {
    switch self {
    case .home: "house.fill"
    case .subscriptions: "rectangle.stack.badge.play"
    case .trending: "flame.fill"
    case .music: "music.note"
    case .gaming: "gamecontroller.fill"
    case .news: "newspaper.fill"
    case .movies: "film.fill"
    }
  }

  public var requiresAccount: Bool {
    self == .subscriptions
  }

  public var innerTubeBrowseID: String? {
    switch self {
    case .music: return "UC-9-kyTW8ZkZNDHQJ6FgpwQ"
    default: return nil
    }
  }

  public var searchQuery: String {
    switch self {
    case .home: "YouTube 热门 推荐 视频 2026"
    case .subscriptions: "YouTube 热门 频道 最新更新 2026"
    case .trending: "YouTube 本周热门 流行视频 2026"
    case .music: "热门音乐 MV Live 现场 2026"
    case .gaming: "热门游戏实况 攻略 实机演示 2026"
    case .news: "全球新闻 科技资讯 深度报道 今日"
    case .movies: "热门电影 预告片 影评 2026"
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

  public static func qualityLabel(forHeight height: Int) -> String {
    if height >= 2160 { return "4K · 2160P" }
    if height >= 1440 { return "2K · 1440P" }
    if height >= 1080 { return "1080P" }
    if height >= 720 { return "720P" }
    if height >= 480 { return "480P" }
    if height >= 360 { return "360P" }
    return height > 0 ? "\(height)P" : "自动"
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
    args += [
      "--no-warnings",
      "-f", "best[protocol*=m3u8][height<=2160]/best[ext=mp4]/bestvideo[height<=2160][vcodec^=avc1]+bestaudio[ext=m4a]/best",
      "-g",
      "--",
      url.absoluteString,
    ]
    return args
  }

  /// Parses all playable quality tiers (HLS variants + progressive muxed streams) from `yt-dlp -j`.
  public static func parsePlaybackStreamsJSON(_ data: Data, preferredHeight: Int? = nil) throws -> YouTubeResolvedStreams? {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let formats = (obj["formats"] as? [[String: Any]]) ?? []

    var hlsMasterURL: URL?
    var hlsMasterMaxHeight = 0
    var variantByHeight: [Int: (url: URL, score: Int)] = [:]

    func bucketHeight(_ h: Int) -> Int {
      if h >= 2100 { return 2160 }
      if h >= 1400 { return 1440 }
      if h >= 1000 { return 1080 }
      if h >= 700 { return 720 }
      if h >= 460 { return 480 }
      if h >= 340 { return 360 }
      return h
    }

    for f in formats {
      let proto = (f["protocol"] as? String)?.lowercased() ?? ""
      let vcodec = (f["vcodec"] as? String)?.lowercased() ?? "none"
      let acodec = (f["acodec"] as? String)?.lowercased() ?? "none"
      let height = (f["height"] as? NSNumber)?.intValue ?? 0
      let fps = (f["fps"] as? NSNumber)?.intValue ?? 30

      if proto.contains("m3u8") {
        if let rawMaster = f["manifest_url"] as? String, !rawMaster.isEmpty,
           let mURL = URL(string: rawMaster),
           let scheme = mURL.scheme?.lowercased(), scheme == "http" || scheme == "https" {
          if height >= hlsMasterMaxHeight {
            hlsMasterMaxHeight = max(hlsMasterMaxHeight, height)
            hlsMasterURL = mURL
          }
        }
        if height >= 340,
           let raw = f["url"] as? String, !raw.isEmpty,
           let u = URL(string: raw),
           let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
           vcodec != "none", acodec != "none" {
          let bucket = bucketHeight(height)
          let score = 2000 + fps
          if (variantByHeight[bucket]?.score ?? -1) < score {
            variantByHeight[bucket] = (u, score)
          }
        }
      } else if vcodec != "none", acodec != "none", height >= 340,
                let raw = f["url"] as? String, !raw.isEmpty,
                let u = URL(string: raw),
                let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" {
        let bucket = bucketHeight(height)
        let isMP4 = ((f["ext"] as? String)?.lowercased() == "mp4") ? 500 : 0
        let score = 1000 + isMP4 + fps
        if (variantByHeight[bucket]?.score ?? -1) < score {
          variantByHeight[bucket] = (u, score)
        }
      }
    }

    if let hlsMasterURL, hlsMasterMaxHeight >= 340 {
      let bucket = bucketHeight(hlsMasterMaxHeight)
      variantByHeight[bucket] = (hlsMasterURL, 5000)
    }

    let sortedHeights = variantByHeight.keys.sorted(by: >)
    if !sortedHeights.isEmpty {
      let urlByHeight = variantByHeight.mapValues(\.url)
      let options = sortedHeights.map { h in
        PlaybackQualityOption(id: h, title: qualityLabel(forHeight: h), available: true, reason: nil)
      }
      let chosenHeight: Int
      if let pref = preferredHeight, urlByHeight[pref] != nil {
        chosenHeight = pref
      } else if let pref = preferredHeight, let nearest = sortedHeights.first(where: { $0 <= pref }) {
        chosenHeight = nearest
      } else if hlsMasterURL != nil, hlsMasterMaxHeight >= 340 {
        chosenHeight = bucketHeight(hlsMasterMaxHeight)
      } else {
        chosenHeight = sortedHeights[0]
      }
      if let chosenURL = urlByHeight[chosenHeight] {
        return YouTubeResolvedStreams(
          selectedURL: chosenURL,
          selectedHeight: chosenHeight,
          selectedTitle: qualityLabel(forHeight: chosenHeight),
          options: options,
          urlByHeight: urlByHeight
        )
      }
    }

    if let hlsMasterURL {
      let h = hlsMasterMaxHeight > 0 ? bucketHeight(hlsMasterMaxHeight) : 1080
      let opt = PlaybackQualityOption(id: h, title: qualityLabel(forHeight: h), available: true, reason: nil)
      return YouTubeResolvedStreams(selectedURL: hlsMasterURL, selectedHeight: h, selectedTitle: opt.title, options: [opt], urlByHeight: [h: hlsMasterURL])
    }

    if let raw = obj["url"] as? String, let url = URL(string: raw),
       let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
      let h = (obj["height"] as? NSNumber)?.intValue ?? 720
      let bucket = h >= 340 ? bucketHeight(h) : 720
      let opt = PlaybackQualityOption(id: bucket, title: qualityLabel(forHeight: bucket), available: true, reason: nil)
      return YouTubeResolvedStreams(selectedURL: url, selectedHeight: bucket, selectedTitle: opt.title, options: [opt], urlByHeight: [bucket: url])
    }
    return nil
  }

  public static func parsePlaybackURLJSON(_ data: Data) throws -> URL? {
    try parsePlaybackStreamsJSON(data)?.selectedURL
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

  public static func parseInnerTubeJSON(_ data: Data, limit: Int = 36) -> [YouTubeVideoEntry] {
    guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
    return extractEntries(from: root, limit: limit)
  }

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
    return extractEntries(from: root, limit: limit)
  }

  private static func extractEntries(from root: Any, limit: Int) -> [YouTubeVideoEntry] {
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
          var thumb = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")!
          if let contentImg = lockup["contentImage"] as? [String: Any],
             let thumbVM = contentImg["thumbnailViewModel"] as? [String: Any],
             let image = thumbVM["image"] as? [String: Any],
             let sources = image["sources"] as? [[String: Any]],
             let best = sources.last(where: { ($0["url"] as? String)?.hasPrefix("https://") == true }),
             let urlStr = best["url"] as? String,
             let parsed = URL(string: urlStr) {
            thumb = parsed
          }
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
