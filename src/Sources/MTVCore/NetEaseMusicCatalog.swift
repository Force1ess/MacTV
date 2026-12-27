import Foundation

public struct NetEaseTrack: Equatable, Identifiable, Sendable {
  public let id: String
  public let title: String
  public let artist: String
  public let album: String
  public let coverURL: URL?
  public let durationSeconds: Int
  public let isVIP: Bool

  public init(id: String, title: String, artist: String, album: String, coverURL: URL?, durationSeconds: Int, isVIP: Bool) {
    self.id = id
    self.title = title
    self.artist = artist
    self.album = album
    self.coverURL = coverURL
    self.durationSeconds = durationSeconds
    self.isVIP = isVIP
  }

  public var formattedSubtitle: String {
    var parts: [String] = []
    if !artist.isEmpty { parts.append(artist) }
    if !album.isEmpty { parts.append(album) }
    if isVIP { parts.append("VIP") }
    return parts.joined(separator: " · ")
  }
}

public struct LyricLine: Equatable, Sendable {
  public let time: Double
  public let text: String
  public init(time: Double, text: String) {
    self.time = time
    self.text = text
  }
}

public enum NetEaseChart: String, CaseIterable, Sendable {
  case hot = "3778678"
  case soaring = "19723756"
  case newSongs = "3779629"
  case original = "2884035"
  case western = "2809513713"

  public var title: String {
    switch self {
    case .hot: "热歌榜"
    case .soaring: "飙升榜"
    case .newSongs: "新歌榜"
    case .original: "原创榜"
    case .western: "欧美热歌榜"
    }
  }

  public var symbol: String {
    switch self {
    case .hot: "flame.fill"
    case .soaring: "chart.line.uptrend.xyaxis"
    case .newSongs: "sparkles"
    case .original: "guitars.fill"
    case .western: "globe"
    }
  }
}

public enum NetEaseMusicCatalog {
  public static func isValidTrackID(_ id: String) -> Bool {
    !id.isEmpty && id.count <= 20 && id.allSatisfy(\.isNumber)
  }

  public static func parsePlaylistDetailJSON(_ data: Data, limit: Int = 80) throws -> [NetEaseTrack] {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = obj["result"] as? [String: Any],
          let rawTracks = result["tracks"] as? [[String: Any]] else { return [] }
    return rawTracks.prefix(limit).compactMap(parseTrackObject)
  }

  public static func parseSearchJSON(_ data: Data) throws -> [NetEaseTrack] {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = obj["result"] as? [String: Any],
          let rawSongs = result["songs"] as? [[String: Any]] else { return [] }
    return rawSongs.compactMap(parseTrackObject)
  }

  public static func parseSongURLJSON(_ data: Data) throws -> URL? {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = obj["data"] as? [[String: Any]],
          let first = list.first,
          let rawURL = first["url"] as? String, !rawURL.isEmpty else { return nil }
    let normalized = rawURL.hasPrefix("http://") ? "https://" + rawURL.dropFirst("http://".count) : rawURL
    return URL(string: normalized) ?? URL(string: rawURL)
  }

  public static func parseLyricsJSON(_ data: Data) -> [LyricLine] {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let lrc = obj["lrc"] as? [String: Any],
          let lyricText = lrc["lyric"] as? String else { return [] }
    return parseLRC(lyricText)
  }

  public static func parseLRC(_ text: String) -> [LyricLine] {
    let pattern = #"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    var lines: [LyricLine] = []
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = String(rawLine)
      let ns = line as NSString
      let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
      guard !matches.isEmpty else { continue }
      let content = regex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !content.isEmpty else { continue }
      for m in matches {
        let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
        let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
        var frac = 0.0
        if m.range(at: 3).location != NSNotFound {
          let fStr = ns.substring(with: m.range(at: 3))
          if let fVal = Double(fStr) {
            frac = fStr.count == 3 ? fVal / 1000.0 : (fStr.count == 2 ? fVal / 100.0 : fVal / 10.0)
          }
        }
        lines.append(LyricLine(time: min * 60 + sec + frac, text: content))
      }
    }
    return lines.sorted { $0.time < $1.time }
  }

  public static func activeLyricIndex(in lines: [LyricLine], at seconds: Double) -> Int? {
    guard !lines.isEmpty else { return nil }
    var active: Int?
    for (idx, line) in lines.enumerated() {
      if line.time <= seconds + 0.25 {
        active = idx
      } else {
        break
      }
    }
    return active
  }

  private static func parseTrackObject(_ dict: [String: Any]) -> NetEaseTrack? {
    guard let idNum = dict["id"] as? NSNumber else { return nil }
    let id = idNum.stringValue
    guard isValidTrackID(id), let title = dict["name"] as? String, !title.isEmpty else { return nil }
    let artistsArr = (dict["artists"] as? [[String: Any]]) ?? (dict["ar"] as? [[String: Any]]) ?? []
    let artist = artistsArr.compactMap { $0["name"] as? String }.joined(separator: " / ")
    let albumObj = (dict["album"] as? [String: Any]) ?? (dict["al"] as? [String: Any])
    let album = (albumObj?["name"] as? String) ?? ""
    var coverURL: URL?
    if let picStr = albumObj?["picUrl"] as? String, !picStr.isEmpty {
      let httpsPic = picStr.hasPrefix("http://") ? "https://" + picStr.dropFirst("http://".count) : picStr
      coverURL = URL(string: httpsPic + "?param=400y400")
    }
    let durationMs = (dict["duration"] as? NSNumber)?.intValue ?? (dict["dt"] as? NSNumber)?.intValue ?? 0
    let fee = (dict["fee"] as? NSNumber)?.intValue ?? 0
    return NetEaseTrack(
      id: id,
      title: title,
      artist: artist,
      album: album,
      coverURL: coverURL,
      durationSeconds: durationMs / 1000,
      isVIP: fee == 1
    )
  }
}
