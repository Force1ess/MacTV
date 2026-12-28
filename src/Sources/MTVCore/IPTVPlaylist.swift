import Foundation

public struct IPTVSourceConfig: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let name: String
  public let url: String
  public let isBuiltIn: Bool

  public init(id: String, name: String, url: String, isBuiltIn: Bool = false) {
    self.id = id
    self.name = name
    self.url = url
    self.isBuiltIn = isBuiltIn
  }
}

public struct IPTVChannel: Equatable, Identifiable, Codable, Sendable {
  public let id: String
  public let title: String
  public let group: String
  public let streamURL: URL
  public let backupURLs: [URL]
  public let logoURL: URL?

  public var candidateURLs: [URL] {
    [streamURL] + backupURLs
  }

  public init(
    id: String,
    title: String,
    group: String,
    streamURL: URL,
    backupURLs: [URL] = [],
    logoURL: URL? = nil
  ) {
    self.id = id
    self.title = title
    self.group = group
    self.streamURL = streamURL
    self.backupURLs = backupURLs
    self.logoURL = logoURL
  }
}

public enum IPTVPlaylist {
  public static let builtInSources: [IPTVSourceConfig] = [
    IPTVSourceConfig(
      id: "builtin.fast.merged",
      name: "国内极速精选（多源竞速）",
      url: "https://live.zbds.top/tv/iptv4.m3u",
      isBuiltIn: true
    ),
    IPTVSourceConfig(
      id: "builtin.guovin",
      name: "央视卫视全集（Guovin）",
      url: "https://raw.githubusercontent.com/Guovin/iptv-api/gd/output/result.m3u",
      isBuiltIn: true
    ),
    IPTVSourceConfig(
      id: "builtin.vbskycn.ipv4",
      name: "国内极速直连（低延迟 CDN）",
      url: "https://live.zbds.top/tv/iptv4.m3u",
      isBuiltIn: true
    ),
    IPTVSourceConfig(
      id: "builtin.iptvorg.cn",
      name: "中文国际频道（iptv-org）",
      url: "https://iptv-org.github.io/iptv/countries/cn.m3u",
      isBuiltIn: true
    ),
  ]

  public static func isValidSourceURL(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else { return nil }
    return url
  }

  public static func parseM3U(_ rawText: String, limit: Int = 800) -> [IPTVChannel] {
    let text = rawText.replacingOccurrences(of: "\u{FEFF}", with: "")
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }

    struct MutableChannel {
      let title: String
      let group: String
      var urls: [URL]
      var logoURL: URL?
    }

    var ordered: [MutableChannel] = []
    var keyToIndex: [String: Int] = [:]
    var seenURLs = Set<String>()
    var pendingTitle: String?
    var pendingGroup: String = "默认分组"
    var pendingLogo: URL?

    for line in lines {
      if line.isEmpty { continue }
      if line.hasPrefix("#EXTINF:") {
        let meta = String(line.dropFirst("#EXTINF:".count))
        let commaSplit = splitExtInfHeader(meta)
        let attrs = parseAttributes(commaSplit.attributes)
        let displayTitle = commaSplit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let tvgName = attrs["tvg-name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        pendingTitle = !displayTitle.isEmpty ? displayTitle : (!tvgName.isEmpty ? tvgName : nil)
        let grp = cleanGroupTitle(attrs["group-title"] ?? "")
        pendingGroup = grp.isEmpty ? "其他频道" : grp
        if let logoRaw = attrs["tvg-logo"], let logo = isValidSourceURL(logoRaw) {
          pendingLogo = logo
        } else {
          pendingLogo = nil
        }
      } else if line.hasPrefix("#") {
        continue
      } else if let streamURL = isValidSourceURL(line) {
        let title = (pendingTitle ?? streamURL.lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
        let group = pendingGroup
        let logo = pendingLogo
        pendingTitle = nil
        pendingLogo = nil

        if isMetadataPseudoChannel(title: title, group: group) {
          continue
        }
        let urlKey = streamURL.absoluteString
        guard seenURLs.insert(urlKey).inserted else { continue }

        let dedupKey = "\(group.lowercased())|\(normalizedChannelKey(title))"
        if let existingIdx = keyToIndex[dedupKey] {
          if ordered[existingIdx].urls.count < 6 {
            ordered[existingIdx].urls.append(streamURL)
          }
          if ordered[existingIdx].logoURL == nil, let logo {
            ordered[existingIdx].logoURL = logo
          }
        } else {
          if ordered.count >= limit { continue }
          keyToIndex[dedupKey] = ordered.count
          ordered.append(MutableChannel(title: title, group: group, urls: [streamURL], logoURL: logo))
        }
      }
    }

    return ordered.enumerated().map { idx, entry in
      let primary = entry.urls[0]
      let backups = Array(entry.urls.dropFirst())
      return IPTVChannel(
        id: "iptv:\(idx):\(primary.absoluteString.hashValue)",
        title: entry.title,
        group: entry.group,
        streamURL: primary,
        backupURLs: backups,
        logoURL: entry.logoURL
      )
    }
  }

  public static func groups(in channels: [IPTVChannel]) -> [String] {
    var seen = Set<String>()
    var ordered: [String] = []
    for ch in channels {
      if seen.insert(ch.group).inserted {
        ordered.append(ch.group)
      }
    }
    return ordered
  }

  private static func isMetadataPseudoChannel(title: String, group: String) -> Bool {
    if group.contains("更新时间") || group.contains("公告") || title.contains("更新时间") {
      return true
    }
    // Filter timestamp-only lines like "2026-08-27 14:06:22"
    let datePattern = #"^\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2}(\s+\d{1,2}:\d{2}(:\d{2})?)?$"#
    if title.range(of: datePattern, options: .regularExpression) != nil {
      return true
    }
    return false
  }

  public static func cleanGroupTitle(_ raw: String) -> String {
    var scalars = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
    while let first = scalars.first {
      let v = first.value
      let isLeadingNoise = first.properties.isEmojiPresentation
        || v == 0xFE0F || v == 0x200D || v == 0x20E3
        || (0x2600...0x27BF).contains(v)
        || (0x1F300...0x1FAFF).contains(v)
        || CharacterSet.whitespacesAndNewlines.contains(first)
      if isLeadingNoise {
        scalars.removeFirst()
      } else {
        break
      }
    }
    let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
  }


  private static func splitExtInfHeader(_ meta: String) -> (attributes: String, title: String) {
    var inQuotes = false
    for idx in meta.indices {
      let ch = meta[idx]
      if ch == "\"" {
        inQuotes.toggle()
      } else if ch == "," && !inQuotes {
        let attrs = String(meta[..<idx])
        let title = String(meta[meta.index(after: idx)...])
        return (attrs, title)
      }
    }
    return (meta, "")
  }

  private static func parseAttributes(_ raw: String) -> [String: String] {
    var result: [String: String] = [:]
    let pattern = #"([A-Za-z0-9_-]+)="([^"]*)""#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
    let ns = raw as NSString
    let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
    for match in matches where match.numberOfRanges == 3 {
      let key = ns.substring(with: match.range(at: 1)).lowercased()
      let val = ns.substring(with: match.range(at: 2))
      result[key] = val
    }
    return result
  }

  public static func normalizedChannelKey(_ rawTitle: String) -> String {
    let upper = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    var key = upper
      .replacingOccurrences(of: " ", with: "")
      .replacingOccurrences(of: "-", with: "")
      .replacingOccurrences(of: "_", with: "")
      .replacingOccurrences(of: "高清", with: "")
      .replacingOccurrences(of: "超清", with: "")
      .replacingOccurrences(of: "4K", with: "")
      .replacingOccurrences(of: "HD", with: "")
      .replacingOccurrences(of: "综合", with: "")
    if key.hasPrefix("CCTV") {
      let suffix = key.dropFirst(4).prefix(while: { $0.isNumber || $0 == "+" })
      if !suffix.isEmpty { key = "CCTV" + suffix }
    }
    return key
  }

  /// Merges channels from multiple playlists (earlier lists get URL priority, e.g. fast domestic CDNs first).
  public static func mergePlaylists(_ lists: [[IPTVChannel]], limit: Int = 800) -> [IPTVChannel] {
    struct Entry {
      var title: String
      var group: String
      var urls: [URL]
      var logoURL: URL?
    }
    var ordered: [Entry] = []
    var keyToIdx: [String: Int] = [:]
    var seenURLs = Set<String>()

    for list in lists {
      for ch in list {
        let key = normalizedChannelKey(ch.title)
        let fresh = ch.candidateURLs.filter { seenURLs.insert($0.absoluteString).inserted }
        if let idx = keyToIdx[key] {
          if !fresh.isEmpty {
            ordered[idx].urls.append(contentsOf: fresh)
          }
          if ordered[idx].logoURL == nil, let logo = ch.logoURL {
            ordered[idx].logoURL = logo
          }
          if ordered[idx].group == "默认分组" && ch.group != "默认分组" {
            ordered[idx].group = ch.group
          }
        } else if !fresh.isEmpty, ordered.count < limit {
          keyToIdx[key] = ordered.count
          ordered.append(Entry(title: ch.title, group: ch.group, urls: fresh, logoURL: ch.logoURL))
        }
      }
    }

    return ordered.enumerated().map { idx, item in
      let primary = item.urls[0]
      let backups = Array(item.urls.dropFirst())
      return IPTVChannel(
        id: "iptv:\(idx):\(item.title.hashValue)",
        title: item.title,
        group: item.group,
        streamURL: primary,
        backupURLs: backups,
        logoURL: item.logoURL
      )
    }
  }
}
