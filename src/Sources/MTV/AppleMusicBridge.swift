import Foundation
import MTVCore

/// Native Apple Music bridge via macOS Music.app Apple Events (JXA + NSAppleScript).
/// Strictly lazy: never contacts Music.app at MacTV launch.
actor AppleMusicBridge {
  static let shared = AppleMusicBridge()
  static let prefix = "apple-music:"

  struct PlaybackStatus: Sendable {
    let state: String          // "playing", "paused", "stopped"
    let position: Double
    let duration: Double
    let volume: Int            // 0...100
    let trackID: String
    let title: String
    let subtitle: String
  }

  private struct CachedTrack: Sendable {
    let id: String
    let playlistID: String
    let title: String
    let subtitle: String
    let duration: Double
  }

  private struct CachedPlaylist: Sendable {
    let id: String
    let name: String
    let count: Int
    let coverTrackID: String?
  }

  private let pageSize = 120
  private let artworkGate = AsyncWorkGate(limit: 2)
  private let artworkCache = NSCache<NSString, NSData>()
  private var cachedPlaylists: (fetchedAt: Date, list: [CachedPlaylist])?
  private var cachedTracks: [String: (fetchedAt: Date, tracks: [CachedTrack])] = [:]

  private init() {
    artworkCache.totalCostLimit = 24_000_000
  }

  func release() {
    cachedPlaylists = nil
    cachedTracks.removeAll()
  }

  // MARK: - Browsing & Searching

  func browse(owner: String, input: [String: String], cancellation: NativeLibraryCancellation) async throws -> Data {
    guard SystemPermissions.appleMusicStatus() == .granted else {
      throw MTVError.message("Apple Music 控制权限尚未授予。请前往「设置 → 使用引导」一次性完成权限配置，日常浏览不会重复弹窗。")
    }
    let reference = input["reference"] ?? ""
    let query = (input["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let pageIndex = max(0, Int(input["page"] ?? "0") ?? 0)

    if !query.isEmpty {
      let tracks = try await searchTracks(query: query, cancellation: cancellation)
      let items = tracks.map { trackItem($0, owner: owner) }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    if reference.isEmpty {
      let playlists = try await fetchPlaylists(cancellation: cancellation)
      let items: [[String: Any]] = playlists.map { pl in
        var row: [String: Any] = [
          "id": "apple-music-pl:" + pl.id,
          "title": pl.name,
          "subtitle": "\(pl.count) 首",
          "source": owner,
          "reference": Self.prefix + "playlist:" + pl.id,
          "kind": "folder",
          "overview": ""
        ]
        if let cover = pl.coverTrackID, !cover.isEmpty {
          row["artworkReference"] = Self.prefix + "track:" + cover
        }
        return row
      }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    let playlistPrefix = Self.prefix + "playlist:"
    if reference.hasPrefix(playlistPrefix) {
      let playlistID = String(reference.dropFirst(playlistPrefix.count))
      guard Self.isSafePersistentID(playlistID) else {
        throw MTVError.message("Invalid Apple Music playlist reference")
      }
      let tracks = try await fetchPlaylistTracks(playlistID: playlistID, cancellation: cancellation)
      let start = pageIndex * pageSize
      guard start < tracks.count else {
        return try JSONSerialization.data(withJSONObject: ["items": []])
      }
      let end = min(tracks.count, start + pageSize)
      let slice = tracks[start..<end].map { trackItem($0, owner: owner) }
      var payload: [String: Any] = ["items": slice]
      if end < tracks.count { payload["next"] = String(pageIndex + 1) }
      return try JSONSerialization.data(withJSONObject: payload)
    }

    throw MTVError.message("Unsupported Apple Music reference")
  }

  private func trackItem(_ track: CachedTrack, owner: String) -> [String: Any] {
    [
      "id": "apple-music-track:" + track.id,
      "title": track.title,
      "subtitle": track.subtitle,
      "source": owner,
      "reference": Self.prefix + "track:" + track.playlistID + ":" + track.id,
      "kind": "audio",
      "artworkReference": Self.prefix + "track:" + track.id,
      "overview": ""
    ]
  }

  private func fetchPlaylists(cancellation: NativeLibraryCancellation) async throws -> [CachedPlaylist] {
    if let cached = cachedPlaylists, Date().timeIntervalSince(cached.fetchedAt) < 20 {
      return cached.list
    }
    let script = """
    var m = Application("Music");
    var pls = m.userPlaylists();
    var names = m.userPlaylists.name();
    var ids = m.userPlaylists.persistentID();
    var out = [];
    for (var i = 0; i < pls.length; i++) {
      var p = pls[i];
      var count = 0;
      var cover = "";
      try {
        count = p.tracks.length;
        if (count > 0) { cover = String(p.tracks[0].persistentID()); }
      } catch(e) {}
      if (count > 0) {
        out.push({id: String(ids[i]), name: String(names[i]), count: count, cover: cover});
      }
    }
    JSON.stringify(out);
    """
    let output = try await runJXA(script, timeout: 8, cancellation: cancellation)
    guard let data = output.data(using: .utf8),
          let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      throw MTVError.message("无法读取 Apple Music 歌单")
    }
    var list: [CachedPlaylist] = rows.compactMap { row in
      guard let id = row["id"] as? String, let name = row["name"] as? String, Self.isSafePersistentID(id) else {
        return nil
      }
      let count = (row["count"] as? Int) ?? 0
      let cover = row["cover"] as? String
      return CachedPlaylist(id: id, name: name, count: count, coverTrackID: cover?.isEmpty == true ? nil : cover)
    }
    // Put Favorites first, keep custom playlists prominent, and place the giant "音乐" library playlist after them.
    list.sort { a, b in
      func rank(_ name: String) -> Int {
        if name == "喜爱歌曲" || name.caseInsensitiveCompare("Favorite Songs") == .orderedSame { return 0 }
        if name == "音乐" || name.caseInsensitiveCompare("Music") == .orderedSame { return 2 }
        return 1
      }
      let ra = rank(a.name), rb = rank(b.name)
      if ra != rb { return ra < rb }
      return false
    }
    cachedPlaylists = (Date(), list)
    return list
  }

  private func fetchPlaylistTracks(playlistID: String, cancellation: NativeLibraryCancellation) async throws -> [CachedTrack] {
    if let cached = cachedTracks[playlistID], Date().timeIntervalSince(cached.fetchedAt) < 30 {
      return cached.tracks
    }
    let script = """
    var m = Application("Music");
    var matches = m.userPlaylists.whose({persistentID: "\(playlistID)"})();
    if (!matches || matches.length === 0) { JSON.stringify([]); }
    else {
      var pl = matches[0];
      var ids = pl.tracks.persistentID();
      var names = pl.tracks.name();
      var artists = pl.tracks.artist();
      var albums = pl.tracks.album();
      var durs = pl.tracks.duration();
      var clouds = pl.tracks.cloudStatus();
      var out = [];
      for (var i = 0; i < ids.length; i++) {
        var cloud = String(clouds[i] || "");
        if (cloud === "no longer available") continue;
        var artist = String(artists[i] || "");
        var album = String(albums[i] || "");
        var sub = artist && album ? (artist + " · " + album) : (artist || album);
        out.push({
          id: String(ids[i]),
          title: String(names[i] || "未命名曲目"),
          subtitle: sub,
          duration: Number(durs[i] || 0)
        });
      }
      JSON.stringify(out);
    }
    """
    let output = try await runJXA(script, timeout: 10, cancellation: cancellation)
    guard let data = output.data(using: .utf8),
          let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      throw MTVError.message("无法读取 Apple Music 歌单曲目")
    }
    let tracks: [CachedTrack] = rows.compactMap { row in
      guard let id = row["id"] as? String, Self.isSafePersistentID(id),
            let title = row["title"] as? String else { return nil }
      let subtitle = (row["subtitle"] as? String) ?? ""
      let duration = (row["duration"] as? Double) ?? 0
      return CachedTrack(id: id, playlistID: playlistID, title: title, subtitle: subtitle, duration: duration)
    }
    cachedTracks[playlistID] = (Date(), tracks)
    return tracks
  }

  private func searchTracks(query: String, cancellation: NativeLibraryCancellation) async throws -> [CachedTrack] {
    let encodedQuery = try String(data: JSONSerialization.data(withJSONObject: [query]), encoding: .utf8) ?? "[]"
    let script = """
    var q = (\(encodedQuery))[0].toLowerCase();
    var m = Application("Music");
    var pl = m.libraryPlaylists[0];
    var ids = pl.tracks.persistentID();
    var names = pl.tracks.name();
    var artists = pl.tracks.artist();
    var albums = pl.tracks.album();
    var durs = pl.tracks.duration();
    var clouds = pl.tracks.cloudStatus();
    var out = [];
    for (var i = 0; i < ids.length && out.length < 80; i++) {
      var cloud = String(clouds[i] || "");
      if (cloud === "no longer available") continue;
      var title = String(names[i] || "");
      var artist = String(artists[i] || "");
      var album = String(albums[i] || "");
      if (title.toLowerCase().indexOf(q) !== -1 || artist.toLowerCase().indexOf(q) !== -1 || album.toLowerCase().indexOf(q) !== -1) {
        var sub = artist && album ? (artist + " · " + album) : (artist || album);
        out.push({id: String(ids[i]), title: title, subtitle: sub, duration: Number(durs[i] || 0)});
      }
    }
    JSON.stringify(out);
    """
    let output = try await runJXA(script, timeout: 10, cancellation: cancellation)
    guard let data = output.data(using: .utf8),
          let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return []
    }
    return rows.compactMap { row in
      guard let id = row["id"] as? String, Self.isSafePersistentID(id),
            let title = row["title"] as? String else { return nil }
      return CachedTrack(
        id: id,
        playlistID: "library",
        title: title,
        subtitle: (row["subtitle"] as? String) ?? "",
        duration: (row["duration"] as? Double) ?? 0
      )
    }
  }

  // MARK: - Album Artwork

  func artworkData(trackID: String) async throws -> Data {
    guard SystemPermissions.appleMusicStatus() == .granted else {
      throw MTVError.message("Apple Music permission not granted")
    }
    guard Self.isSafePersistentID(trackID) else {
      throw MTVError.message("Invalid Apple Music track identifier")
    }
    let key = trackID as NSString
    if let cached = artworkCache.object(forKey: key) { return cached as Data }
    let data = try await artworkGate.run {
      try await Task.detached(priority: .utility) { () -> Data in
        let source = """
        tell application "Music"
          set t to first track of library playlist 1 whose persistent ID is "\(trackID)"
          return raw data of artwork 1 of t
        end tell
        """
        guard let script = NSAppleScript(source: source) else {
          throw MTVError.message("Artwork script failed")
        }
        var err: NSDictionary?
        let descriptor = script.executeAndReturnError(&err)
        let bytes = descriptor.data
        guard !bytes.isEmpty, bytes.count <= 10_000_000 else {
          throw MTVError.message("This song has no embedded artwork.")
        }
        return bytes
      }.value
    }
    artworkCache.setObject(data as NSData, forKey: key, cost: data.count)
    return data
  }

  // MARK: - Playback Controls (Background Music.app, Never Steals Focus)

  func play(reference: String) async throws {
    guard SystemPermissions.appleMusicStatus() == .granted else {
      throw MTVError.message("Apple Music 控制权限尚未授予。请前往「设置 → 使用引导」完成一次授权。")
    }
    let prefix = Self.prefix + "track:"
    guard reference.hasPrefix(prefix) else {
      throw MTVError.message("Invalid Apple Music track reference")
    }
    let rest = String(reference.dropFirst(prefix.count))
    let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
    let playlistID = parts.count == 2 ? parts[0] : "library"
    let trackID = parts.count == 2 ? parts[1] : parts[0]
    guard Self.isSafePersistentID(trackID),
          playlistID == "library" || Self.isSafePersistentID(playlistID) else {
      throw MTVError.message("Invalid Apple Music track ID")
    }
    let targetExpr: String
    if playlistID == "library" {
      targetExpr = """
      var pl = m.libraryPlaylists[0];
      var matches = pl.tracks.whose({persistentID: "\(trackID)"})();
      """
    } else {
      targetExpr = """
      var pls = m.userPlaylists.whose({persistentID: "\(playlistID)"})();
      var pl = (pls && pls.length > 0) ? pls[0] : m.libraryPlaylists[0];
      var matches = pl.tracks.whose({persistentID: "\(trackID)"})();
      if (!matches || matches.length === 0) {
        matches = m.libraryPlaylists[0].tracks.whose({persistentID: "\(trackID)"})();
      }
      """
    }
    let script = """
    var m = Application("Music");
    \(targetExpr)
    if (!matches || matches.length === 0) { throw new Error("Track not found"); }
    m.play(matches[0]);
    "ok";
    """
    _ = try await runJXA(script, timeout: 8, cancellation: nil)
  }

  func togglePlayPause() async {
    _ = try? await runJXA("Application(\"Music\").playpause(); \"ok\";", timeout: 4, cancellation: nil)
  }

  func pause() async {
    _ = try? await runJXA("var m = Application(\"Music\"); if (m.running()) { m.pause(); } \"ok\";", timeout: 4, cancellation: nil)
  }

  func seek(to seconds: Double) async {
    let clamped = max(0, seconds)
    _ = try? await runJXA("var m = Application(\"Music\"); if (m.running()) { m.playerPosition = \(clamped); } \"ok\";", timeout: 4, cancellation: nil)
  }

  func setVolume(_ percent: Int) async {
    let clamped = min(100, max(0, percent))
    _ = try? await runJXA("var m = Application(\"Music\"); if (m.running()) { m.soundVolume = \(clamped); } \"ok\";", timeout: 4, cancellation: nil)
  }

  func status() async -> PlaybackStatus? {
    let script = """
    var m = Application("Music");
    if (!m.running()) { JSON.stringify({state: "stopped", position: 0, duration: 0, volume: 100, trackID: "", title: "", subtitle: ""}); }
    else {
      var st = String(m.playerState());
      var pos = 0, dur = 0, tid = "", title = "", sub = "";
      try { pos = Number(m.playerPosition() || 0); } catch(e) {}
      try {
        var t = m.currentTrack();
        tid = String(t.persistentID() || "");
        title = String(t.name() || "");
        var ar = String(t.artist() || ""), al = String(t.album() || "");
        sub = ar && al ? (ar + " · " + al) : (ar || al);
        dur = Number(t.duration() || 0);
      } catch(e) {}
      JSON.stringify({state: st, position: pos, duration: dur, volume: Number(m.soundVolume() || 100), trackID: tid, title: title, subtitle: sub});
    }
    """
    guard let output = try? await runJXA(script, timeout: 4, cancellation: nil),
          let data = output.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    return PlaybackStatus(
      state: (obj["state"] as? String) ?? "stopped",
      position: (obj["position"] as? Double) ?? 0,
      duration: (obj["duration"] as? Double) ?? 0,
      volume: (obj["volume"] as? Int) ?? 100,
      trackID: (obj["trackID"] as? String) ?? "",
      title: (obj["title"] as? String) ?? "",
      subtitle: (obj["subtitle"] as? String) ?? ""
    )
  }

  // MARK: - Subprocess Runner

  private nonisolated static func isSafePersistentID(_ id: String) -> Bool {
    !id.isEmpty && id.count <= 32 && id.range(of: #"^[0-9A-Fa-f]{1,32}$"#, options: .regularExpression) != nil
  }

  private func runJXA(_ script: String, timeout: Double, cancellation: NativeLibraryCancellation?) async throws -> String {
    _ = cancellation
    try Task.checkCancellation()
    let process = Process()
    return try await withTaskCancellationHandler {
      try await Task.detached(priority: .userInitiated) {
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer {
          deadline.cancel()
          if process.isRunning { process.terminate() }
          process.waitUntilExit()
          try? stdout.fileHandleForReading.close()
          try? stderr.fileHandleForReading.close()
        }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try Task.checkCancellation()
      guard process.terminationStatus == 0 else {
        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if errMsg.contains("-1743") || errMsg.localizedCaseInsensitiveContains("not authorized") {
          throw MTVError.message("未获得 Apple Music 控制权限。请在「系统设置 → 隐私与安全性 → 自动化」中允许 MacTV 控制「音乐」。")
        }
        throw MTVError.message(errMsg.isEmpty ? "无法连接 Apple Music，请先打开系统「音乐」应用后重试。" : errMsg)
      }
        return String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      }.value
    } onCancel: {
      if process.isRunning { process.terminate() }
    }
  }
}
