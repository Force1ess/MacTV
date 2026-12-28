import AppKit
import Foundation
import MTVCore
import Network
import Security

/// Strictly loopback-only (`127.0.0.1`, ephemeral port) HTTP/JSON bridge authenticated by a
/// per-launch 256-bit random Bearer token. Used exclusively by the embedded DeepSeek Harness
/// Cordis plugin (`mactv-control`) to inspect state and execute MacTV actions.
final class MacTVHarnessBridge: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mactv.deepseek.bridge", qos: .userInitiated)
  private var listener: NWListener?
  private weak var model: AppModel?
  private let token: String
  private(set) var port: UInt16 = 0

  var baseURLString: String { "http://127.0.0.1:\(port)" }
  var authToken: String { token }

  init() {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    self.token = bytes.map { String(format: "%02x", $0) }.joined()
  }

  func start(model: AppModel) async throws -> UInt16 {
    self.model = model
    if port != 0, listener != nil { return port }

    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let newListener = try NWListener(using: params)
    self.listener = newListener

    return try await withCheckedThrowingContinuation { continuation in
      var resumed = false
      newListener.stateUpdateHandler = { [weak self] state in
        switch state {
        case .ready:
          let boundPort = newListener.port?.rawValue ?? 0
          self?.port = boundPort
          if !resumed {
            resumed = true
            continuation.resume(returning: boundPort)
          }
        case .failed(let error):
          if !resumed {
            resumed = true
            continuation.resume(throwing: error)
          }
        default:
          break
        }
      }
      newListener.newConnectionHandler = { [weak self] conn in
        self?.handleConnection(conn)
      }
      newListener.start(queue: queue)
    }
  }

  func stop() {
    listener?.cancel()
    listener = nil
    port = 0
  }

  private func handleConnection(_ connection: NWConnection) {
    connection.start(queue: queue)
    var buffer = Data()

    func readNext() {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
        guard let self else { connection.cancel(); return }
        if let data, !data.isEmpty {
          buffer.append(data)
        }
        if buffer.count > 512_000 {
          self.sendJSON(connection, status: 413, body: ["ok": false, "error": "payload too large"])
          return
        }
        if let parsed = Self.tryParseHTTPRequest(buffer) {
          Task { @MainActor in
            let response = await self.process(parsed)
            self.queue.async {
              self.sendJSON(connection, status: response.status, body: response.body)
            }
          }
          return
        }
        if isComplete || error != nil {
          connection.cancel()
          return
        }
        readNext()
      }
    }
    readNext()
  }

  private struct ParsedHTTP {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
  }

  private static func tryParseHTTPRequest(_ data: Data) -> ParsedHTTP? {
    let separator = Data("\r\n\r\n".utf8)
    guard let headerEnd = data.range(of: separator) else { return nil }
    let headData = data[..<headerEnd.lowerBound]
    guard let headText = String(data: headData, encoding: .utf8) else { return nil }
    let lines = headText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ")
    guard parts.count >= 2 else { return nil }
    let method = String(parts[0])
    let path = String(parts[1])
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      if let colon = line.firstIndex(of: ":") {
        let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        headers[k] = v
      }
    }
    let contentLength = Int(headers["content-length"] ?? "0") ?? 0
    let bodyStart = headerEnd.upperBound
    guard data.count - bodyStart >= contentLength else { return nil }
    let body = data[bodyStart..<(bodyStart + contentLength)]
    return ParsedHTTP(method: method, path: path, headers: headers, body: Data(body))
  }

  private func sendJSON(_ connection: NWConnection, status: Int, body: [String: Any]) {
    let payload = (try? JSONSerialization.data(withJSONObject: body, options: [])) ?? Data("{\"ok\":false}".utf8)
    let reason = status == 200 ? "OK" : (status == 401 ? "Unauthorized" : "Error")
    let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
    var frame = Data(header.utf8)
    frame.append(payload)
    connection.send(content: frame, completion: .contentProcessed { _ in
      connection.cancel()
    })
  }

  private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let ab = Array(a.utf8), bb = Array(b.utf8)
    guard ab.count == bb.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
    return diff == 0
  }

  @MainActor
  private func process(_ req: ParsedHTTP) async -> (status: Int, body: [String: Any]) {
    let expectedAuth = "Bearer \(token)"
    guard let supplied = req.headers["authorization"], Self.constantTimeEqual(supplied, expectedAuth) else {
      return (401, ["ok": false, "error": "unauthorized"])
    }
    guard req.method == "POST", req.path == "/tool" else {
      return (404, ["ok": false, "error": "not found"])
    }
    guard let model else {
      return (503, ["ok": false, "error": "MacTV model unavailable"])
    }
    guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
          let action = obj["action"] as? String else {
      return (400, ["ok": false, "error": "invalid json payload"])
    }
    let args = (obj["arguments"] as? [String: Any]) ?? [:]
    let result = await executeTool(action: action, args: args, model: model)
    return (200, result)
  }

  // MARK: - Tool Dispatcher (@MainActor AppModel)

  @MainActor
  func executeTool(action: String, args: [String: Any], model: AppModel) async -> [String: Any] {
    switch action {
    case "get_state":
      let includeItems = (args["includeItems"] as? Bool) ?? true
      let includeApps = (args["includeApps"] as? Bool) ?? false
      return buildStateSnapshot(model: model, includeItems: includeItems, includeApps: includeApps)

    case "navigate_tab":
      guard let tab = (args["tab"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing tab"]
      }
      if model.playbackPresented { model.stopPlayback() }
      model.closeContextSidebar(restoreFocus: false)
      switch tab {
      case "home": model.navigate(.home)
      case "library": model.navigate(.library)
      case "bilibili": model.navigate(.bilibili)
      case "quark":
        if let p = model.plugins.first(where: { $0.id == "mtv.quark" }) { model.openModule(p) }
      case "apps", "extensions": model.navigate(.extensions)
      case "settings": model.navigate(.settings)
      default: return ["ok": false, "error": "unknown tab: \(tab)"]
      }
      return ["ok": true, "tab": tab, "section": model.section.rawValue]

    case "open_plugin":
      guard let raw = (args["plugin"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing plugin"]
      }
      let idMap: [String: String] = [
        "iptv": "mtv.iptv",
        "tv": "mtv.iptv",
        "youtube": "mtv.youtube",
        "netease": "mtv.netease",
        "moonlight": "mtv.moonlight",
        "retroarch": "mtv.retroarch",
        "photos": "community.gallery",
        "gallery": "community.gallery",
        "music": "community.music",
        "bilibili": "mtv.bilibili",
        "quark": "mtv.quark",
      ]
      let targetID = idMap[raw] ?? raw
      guard let plugin = model.plugins.first(where: { $0.id == targetID }) else {
        return ["ok": false, "error": "未找到插件：\(raw)", "available": model.plugins.map(\.id)]
      }
      if model.playbackPresented && targetID != "mtv.iptv" { model.stopPlayback() }
      model.closeContextSidebar(restoreFocus: false)
      model.focusFirstModuleItemOnLoad = true
      model.openModule(plugin)
      if targetID == "mtv.iptv" {
        return ["ok": true, "plugin": plugin.id, "title": plugin.title, "mode": "direct_fullscreen_live"]
      }
      return ["ok": true, "plugin": plugin.id, "title": plugin.title]

    case "open_app":
      guard let query = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
        return ["ok": false, "error": "missing app name"]
      }
      if model.installedApps.isEmpty {
        model.loadInstalledApps()
        try? await Task.sleep(for: .milliseconds(450))
      }
      let aliases: [String: [String]] = [
        "王国之泪": ["zelda", "tears of the kingdom"],
        "塞尔达": ["zelda", "tears of the kingdom"],
        "浏览器": ["chrome", "safari"],
        "访达": ["finder"],
      ]
      var terms = [query.lowercased()]
      for (zh, enList) in aliases where query.contains(zh) {
        terms.append(contentsOf: enList)
      }
      let matched = model.installedApps.first { app in
        let hay = "\(app.name) \(app.bundleID) \(app.path)".lowercased()
        return terms.contains { hay.contains($0) }
      }
      guard let app = matched else {
        return [
          "ok": false,
          "error": "未找到匹配的已安装应用：\(query)",
          "sampleApps": Array(model.installedApps.prefix(20).map(\.name)),
        ]
      }
      model.launchInstalledApp(app)
      return ["ok": true, "launched": app.name, "bundleID": app.bundleID]

    case "search":
      guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
        return ["ok": false, "error": "missing query"]
      }
      let target = (args["target"] as? String)?.lowercased() ?? "current"
      if model.playbackPresented { model.stopPlayback() }
      model.closeContextSidebar(restoreFocus: false)

      switch target {
      case "library":
        model.navigate(.library)
        model.search = query
        model.rebuildFocus()
      case "bilibili":
        if let p = model.plugins.first(where: { $0.id == "mtv.bilibili" }) {
          model.openModule(p)
        }
        model.bilibiliChannel = .search
        model.search = query
        model.loadModule(action: "search", input: ["query": query])
      case "youtube":
        if let p = model.plugins.first(where: { $0.id == "mtv.youtube" }) {
          model.openModule(p)
        }
        model.search = query
        model.loadYouTube(query: query)
      case "netease":
        if let p = model.plugins.first(where: { $0.id == "mtv.netease" }) {
          model.openModule(p)
        }
        model.search = query
        model.loadNetEase(query: query)
      case "retroarch":
        if let p = model.plugins.first(where: { $0.id == "mtv.retroarch" }) {
          model.openModule(p)
        }
        model.search = query
        model.loadRetroArch(query: query)
      default:
        // Search in current active surface
        if model.section == .library {
          model.search = query
          model.rebuildFocus()
        } else if model.section == .bilibili, let pid = model.activePlugin?.id {
          model.search = query
          if pid == "mtv.bilibili" {
            model.bilibiliChannel = .search
            model.loadModule(action: "search", input: ["query": query])
          } else if pid == "mtv.youtube" {
            model.loadYouTube(query: query)
          } else if pid == "mtv.netease" {
            model.loadNetEase(query: query)
          } else if pid == "mtv.retroarch" {
            model.loadRetroArch(query: query)
          } else {
            model.loadModule(action: "search", input: ["query": query])
          }
        } else {
          model.navigate(.library)
          model.search = query
          model.rebuildFocus()
        }
      }

      // Wait briefly (up to 4.5s) for async search results to populate so the LLM sees actual items
      for _ in 0..<22 {
        if !model.loading { break }
        try? await Task.sleep(for: .milliseconds(200))
      }
      let topItems: [[String: Any]] = model.visibleItems.prefix(12).enumerated().map { idx, item in
        ["index": idx + 1, "title": item.title, "subtitle": item.subtitle, "kind": item.kind?.rawValue ?? "video"]
      }
      return ["ok": true, "query": query, "target": target, "count": model.visibleItems.count, "items": topItems]

    case "select_item":
      let items = model.visibleItems
      guard !items.isEmpty else {
        return ["ok": false, "error": "当前页面没有可打开的条目"]
      }
      let chosen: MediaItem?
      if let idx = args["index"] as? Int, idx >= 1, idx <= items.count {
        chosen = items[idx - 1]
      } else if let titleQ = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !titleQ.isEmpty {
        chosen = items.first(where: { $0.title.localizedCaseInsensitiveContains(titleQ) })
      } else {
        chosen = items.first
      }
      guard let item = chosen else {
        return ["ok": false, "error": "未在当前列表找到匹配内容"]
      }
      model.selectContent(item)
      return ["ok": true, "selected": item.title, "source": item.source]

    case "switch_feed":
      guard let feedRaw = (args["feed"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !feedRaw.isEmpty else {
        return ["ok": false, "error": "missing feed"]
      }
      model.closeContextSidebar(restoreFocus: false)
      guard let pid = model.activePlugin?.id else {
        return ["ok": false, "error": "请先进入对应平台页面（如哔哩哔哩、YouTube、网易云或夸克网盘）"]
      }
      if pid == "mtv.youtube" {
        let map: [String: YouTubeChannelFeed] = [
          "home": .home, "推荐": .home,
          "subscriptions": .subscriptions, "订阅": .subscriptions,
          "trending": .trending, "热门": .trending,
          "music": .music, "音乐": .music,
          "gaming": .gaming, "游戏": .gaming,
          "news": .news, "新闻": .news,
          "movies": .movies, "电影": .movies,
        ]
        guard let feed = map[feedRaw] else {
          return ["ok": false, "error": "不支持的 YouTube 分类：\(feedRaw)"]
        }
        model.selectYouTubeFeed(feed)
        return ["ok": true, "platform": "youtube", "feed": feed.title]
      }
      if pid == "mtv.bilibili" {
        let map: [String: BilibiliChannel] = [
          "home": .home, "推荐": .home,
          "popular": .popular, "热门": .popular,
          "ranking": .ranking, "排行榜": .ranking,
          "dynamic": .dynamic, "动态": .dynamic,
          "favorites": .favorites, "收藏": .favorites,
          "watchlater": .watchLater, "稍后再看": .watchLater,
        ]
        guard let ch = map[feedRaw], let idx = BilibiliChannel.allCases.firstIndex(of: ch) else {
          return ["ok": false, "error": "不支持的哔哩哔哩分类：\(feedRaw)"]
        }
        model.focusFirstModuleItemOnLoad = true
        model.selectBilibiliChannel(at: idx, openSearchIfEmpty: false)
        return ["ok": true, "platform": "bilibili", "feed": ch.title]
      }
      if pid == "mtv.netease" {
        if feedRaw == "daily" || feedRaw == "每日推荐" {
          model.selectNetEasePersonalFeed("daily")
          return ["ok": true, "platform": "netease", "feed": "每日推荐"]
        }
        if feedRaw == "liked" || feedRaw == "我喜欢的音乐" {
          model.selectNetEasePersonalFeed("liked")
          return ["ok": true, "platform": "netease", "feed": "我喜欢的音乐"]
        }
        let map: [String: NetEaseChart] = [
          "hot": .hot, "热歌榜": .hot,
          "new": .newSongs, "新歌榜": .newSongs,
          "soaring": .soaring, "飙升榜": .soaring,
          "original": .original, "原创榜": .original,
        ]
        guard let chart = map[feedRaw] else {
          return ["ok": false, "error": "不支持的网易云榜单：\(feedRaw)"]
        }
        model.selectNetEaseChart(chart)
        return ["ok": true, "platform": "netease", "feed": chart.title]
      }
      if pid == "mtv.quark" {
        let map: [String: QuarkSortField] = [
          "name": .name, "名称": .name,
          "date": .date, "modified": .date, "修改日期": .date,
          "size": .size, "文件大小": .size,
        ]
        guard let field = map[feedRaw] else {
          return ["ok": false, "error": "不支持的夸克排序：\(feedRaw)"]
        }
        model.selectQuarkSortField(field)
        return ["ok": true, "platform": "quark", "sort": field.title, "ascending": model.quarkSortAscending]
      }
      return ["ok": false, "error": "当前页面不支持切换分类"]

    case "playback_control":
      guard let cmd = (args["command"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing command"]
      }
      guard model.playbackPresented else {
        return ["ok": false, "error": "当前没有正在播放的视频或音频"]
      }
      switch cmd {
      case "toggle":
        model.playerCommand(1)
        return ["ok": true, "paused": model.paused]
      case "play":
        if model.paused { model.playerCommand(1) }
        return ["ok": true, "paused": model.paused]
      case "pause":
        if !model.paused { model.playerCommand(1) }
        return ["ok": true, "paused": model.paused]
      case "stop":
        model.stopPlayback()
        return ["ok": true, "stopped": true]
      case "seek":
        guard let sec = (args["seconds"] as? NSNumber)?.doubleValue, sec.isFinite, sec >= 0 else {
          return ["ok": false, "error": "invalid seconds"]
        }
        let clamped = model.duration > 0 ? min(sec, max(0, model.duration - 1)) : sec
        let ok = model.seekFromTimeline(clamped)
        return ["ok": ok, "position": clamped]
      case "seek_relative":
        guard let delta = (args["seconds"] as? NSNumber)?.doubleValue, delta.isFinite else {
          return ["ok": false, "error": "invalid delta seconds"]
        }
        let cur = model.player?.currentTime().seconds ?? model.elapsed
        let target = max(0, model.duration > 0 ? min(cur + delta, model.duration - 1) : (cur + delta))
        let ok = model.seekFromTimeline(target)
        return ["ok": ok, "position": target, "delta": delta]
      case "set_rate":
        guard let rate = (args["rate"] as? NSNumber)?.floatValue else {
          return ["ok": false, "error": "missing rate"]
        }
        let nearest = model.playbackRates.min(by: { abs($0 - rate) < abs($1 - rate) }) ?? 1.0
        model.applyPlaybackRate(nearest)
        return ["ok": true, "rate": nearest]
      default:
        return ["ok": false, "error": "unknown playback command: \(cmd)"]
      }

    case "episode_control":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      if let groupQuery = (args["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !groupQuery.isEmpty {
        if let gIdx = model.detailShelf.groups.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(groupQuery) }) {
          model.detailShelf.selectGroup(gIdx)
        }
      }
      switch act {
      case "next":
        guard model.playbackPresented else { return ["ok": false, "error": "当前未在播放中"] }
        if let nextItem = model.adjacentVideo(1) {
          model.stepVideo(1)
          return ["ok": true, "action": "next", "title": nextItem.title]
        }
        return ["ok": false, "error": "已经是最后一集/最后一项"]
      case "previous":
        guard model.playbackPresented else { return ["ok": false, "error": "当前未在播放中"] }
        if let prevItem = model.adjacentVideo(-1) {
          model.stepVideo(-1)
          return ["ok": true, "action": "previous", "title": prevItem.title]
        }
        return ["ok": false, "error": "已经是第一集/第一项"]
      case "list":
        let groups: [[String: Any]] = model.detailShelf.groups.enumerated().map { idx, grp in
          ["index": idx + 1, "title": grp.title, "count": grp.episodes.count]
        }
        let eps: [[String: Any]] = model.detailShelf.currentEpisodes.prefix(40).enumerated().map { idx, ep in
          [
            "index": idx + 1,
            "title": ep.title,
            "playing": ep.id == model.playingItem?.id,
          ]
        }
        return [
          "ok": true,
          "currentTitle": model.playbackTitle,
          "groups": groups,
          "episodes": eps,
          "totalInGroup": model.detailShelf.currentEpisodes.count,
        ]
      case "select":
        let eps = model.detailShelf.currentEpisodes
        guard !eps.isEmpty else {
          return ["ok": false, "error": "当前播放内容没有选集或频道列表"]
        }
        let chosen: MediaItem?
        if let idx = args["index"] as? Int, idx >= 1, idx <= eps.count {
          chosen = eps[idx - 1]
        } else if let q = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
          let normQ = IPTVPlaylist.normalizedChannelKey(q)
          chosen = eps.first(where: { $0.title.localizedCaseInsensitiveContains(q) })
            ?? eps.first(where: { IPTVPlaylist.normalizedChannelKey($0.title) == normQ })
        } else {
          chosen = nil
        }
        guard let target = chosen else {
          return ["ok": false, "error": "未找到指定集数或频道"]
        }
        model.selectInPlayerEpisode(target)
        return ["ok": true, "selected": target.title]
      default:
        return ["ok": false, "error": "unknown episode action: \(act)"]
      }

    case "iptv_channel":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      // Ensure channel list is loaded (disk cache or network)
      if model.iptvChannels.isEmpty {
        let sourceID = model.iptvSelectedSourceID
        let cached = IPTVService.loadCachedChannels(sourceID: sourceID)
        if !cached.isEmpty {
          model.iptvChannels = cached
          model.iptvLoadedSourceID = sourceID
        } else if let src = IPTVService.allSources().first(where: { $0.id == sourceID }) ?? IPTVService.allSources().first {
          if let fetched = try? await IPTVService.fetchChannels(source: src), !fetched.isEmpty {
            model.iptvChannels = fetched
            model.iptvLoadedSourceID = src.id
          }
        }
      }
      guard !model.iptvChannels.isEmpty else {
        return ["ok": false, "error": "直播频道列表尚未就绪"]
      }
      if act == "list" {
        let groupFilter = (args["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let filtered = groupFilter.isEmpty ? model.iptvChannels : model.iptvChannels.filter { $0.group.localizedCaseInsensitiveContains(groupFilter) }
        return [
          "ok": true,
          "groups": Array(IPTVPlaylist.groups(in: model.iptvChannels).prefix(15)),
          "channels": Array(filtered.prefix(40).map { ["title": $0.title, "group": $0.group] }),
          "total": filtered.count,
        ]
      }
      let query = (args["channel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "CCTV-1"
      let normQ = IPTVPlaylist.normalizedChannelKey(query)
      let matched = model.iptvChannels.first(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame })
        ?? model.iptvChannels.first(where: { IPTVPlaylist.normalizedChannelKey($0.title) == normQ })
        ?? model.iptvChannels.first(where: { $0.title.localizedCaseInsensitiveContains(query) })
      guard let ch = matched else {
        return ["ok": false, "error": "未找到直播频道：\(query)"]
      }
      let item = MediaItem(
        id: ch.id,
        title: ch.title,
        subtitle: "\(ch.group) · 直播",
        overview: ch.backupURLs.isEmpty ? "" : L("多线路自动优选"),
        poster: ch.logoURL?.absoluteString,
        url: ch.streamURL.absoluteString,
        source: "mtv.iptv",
        reference: ch.streamURL.absoluteString,
        kind: .video
      )
      model.playIPTVChannel(item)
      return ["ok": true, "playingChannel": ch.title, "group": ch.group]

    case "playback_quality":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      guard model.playbackPresented else {
        return ["ok": false, "error": "当前未在播放中"]
      }
      guard model.hasBilibiliQualityMenu else {
        return ["ok": false, "error": "当前片源未提供可切换清晰度档位"]
      }
      let opts: [[String: Any]] = model.bilibiliQualityOptions.enumerated().map { idx, opt in
        ["index": idx + 1, "id": opt.id, "title": opt.title, "available": opt.available, "active": model.bilibiliActualQuality == opt.id]
      }
      if act == "list" {
        return ["ok": true, "current": model.bilibiliActualQualityTitle, "options": opts]
      }
      let target = (args["quality"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "auto"
      if target == "auto" || target == "自动" {
        model.choosePlaybackQuality(0)
        return ["ok": true, "selected": "自动"]
      }
      if let matchIdx = model.bilibiliQualityOptions.firstIndex(where: { opt in
        opt.available && (String(opt.id) == target || opt.title.lowercased().contains(target))
      }) {
        model.choosePlaybackQuality(matchIdx + 1)
        return ["ok": true, "selected": model.bilibiliQualityOptions[matchIdx].title]
      }
      return ["ok": false, "error": "未找到可用的清晰度档位：\(target)", "options": opts]

    case "playback_tracks":
      guard let kindRaw = (args["kind"] as? String)?.lowercased(),
            let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing kind or action"]
      }
      guard model.playbackPresented else {
        return ["ok": false, "error": "当前未在播放中"]
      }
      let cmdIdx = kindRaw == "subtitle" ? 4 : 3
      model.playerCommand(cmdIdx)
      for _ in 0..<12 {
        if !model.playbackTracks.loading { break }
        try? await Task.sleep(for: .milliseconds(120))
      }
      let options = model.playbackTracks.options
      if act == "list" {
        let list: [[String: Any]] = options.enumerated().map { idx, opt in
          ["index": idx + 1, "title": opt.title, "selected": opt.trackID == model.playbackTracks.selectedID]
        }
        model.playbackTracks.close(notify: false)
        return ["ok": true, "kind": kindRaw, "options": list]
      }
      if act == "off", kindRaw == "subtitle" {
        if let offIdx = options.firstIndex(where: { $0.trackID == 0 || $0.title.contains("关闭") || $0.title.lowercased().contains("off") }) {
          model.playbackTracks.selection = offIdx
          model.playbackTracks.activate()
          return ["ok": true, "subtitle": "off"]
        }
        model.playbackTracks.close(notify: false)
        return ["ok": false, "error": "未找到关闭字幕选项"]
      }
      let q = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      var chosenIdx: Int?
      if let num = Int(q), num >= 1, num <= options.count {
        chosenIdx = num - 1
      } else if !q.isEmpty {
        chosenIdx = options.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(q) })
      }
      guard let idx = chosenIdx else {
        model.playbackTracks.close(notify: false)
        return ["ok": false, "error": "未找到匹配的轨道：\(q)"]
      }
      let title = options[idx].title
      model.playbackTracks.selection = idx
      model.playbackTracks.activate()
      return ["ok": true, "selected": title]

    case "volume_control":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      switch act {
      case "set":
        let pct = (args["percent"] as? NSNumber)?.floatValue ?? 100
        let clamped = min(max(pct, 0), 200) / 100.0
        model.setPlaybackVolume(clamped)
        return ["ok": true, "volumePercent": Int(round(model.playbackVolume * 100))]
      case "up":
        let step = ((args["step"] as? NSNumber)?.floatValue ?? 15) / 100.0
        model.adjustPlaybackVolumeWithHUD(abs(step))
        return ["ok": true, "volumePercent": Int(round(model.playbackVolume * 100))]
      case "down":
        let step = ((args["step"] as? NSNumber)?.floatValue ?? 15) / 100.0
        model.adjustPlaybackVolumeWithHUD(-abs(step))
        return ["ok": true, "volumePercent": Int(round(model.playbackVolume * 100))]
      case "mute":
        if model.playbackVolume > 0 { model.togglePlaybackMute() }
        return ["ok": true, "muted": model.playbackVolume == 0, "volumePercent": Int(round(model.playbackVolume * 100))]
      case "unmute":
        if model.playbackVolume == 0 { model.togglePlaybackMute() }
        return ["ok": true, "muted": model.playbackVolume == 0, "volumePercent": Int(round(model.playbackVolume * 100))]
      case "toggle_mute":
        model.togglePlaybackMute()
        return ["ok": true, "muted": model.playbackVolume == 0, "volumePercent": Int(round(model.playbackVolume * 100))]
      default:
        return ["ok": false, "error": "unknown volume action: \(act)"]
      }

    case "navigation_action":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      switch act {
      case "back": model.handle(.back)
      case "home":
        if model.playbackPresented { model.stopPlayback() }
        model.closeContextSidebar(restoreFocus: false)
        model.navigate(.home)
      case "open_sidebar": model.openContextSidebar()
      case "close_sidebar": model.closeContextSidebar(restoreFocus: true)
      case "refresh":
        if model.section == .library { model.scanLibrary(forceFull: true) }
        else if model.section == .extensions { model.loadInstalledApps() }
        else if model.section == .bilibili { model.loadModule() }
      case "toggle_fullscreen":
        NSApp.keyWindow?.toggleFullScreen(nil)
      default:
        return ["ok": false, "error": "unknown navigation action: \(act)"]
      }
      return ["ok": true, "action": act]

    case "system_settings":
      guard let act = (args["action"] as? String)?.lowercased() else {
        return ["ok": false, "error": "missing action"]
      }
      switch act {
      case "set_appearance":
        guard let raw = (args["appearance"] as? String)?.lowercased(),
              let mode = TVAppearance(rawValue: raw) else {
          return ["ok": false, "error": "invalid appearance"]
        }
        model.appearance = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "mtv.appearance")
        return ["ok": true, "appearance": mode.rawValue]
      case "set_loudness":
        let enabled = (args["enabled"] as? Bool) ?? !model.loudnessEqualization
        model.loudnessEqualization = enabled
        UserDefaults.standard.set(enabled, forKey: "mtv.audio.loudnessEqualization")
        return ["ok": true, "loudnessEqualization": enabled]
      case "open_panel":
        let panel = (args["panel"] as? String)?.lowercased() ?? ""
        if model.playbackPresented { model.stopPlayback() }
        model.navigate(.settings)
        switch panel {
        case "wifi": model.wifi.present()
        case "bluetooth": model.bluetooth.present()
        case "accounts":
          for p in model.accountPlugins { model.login.refresh(p) }
          model.accountSettingsIndex = 0
          model.accountSettingsVisible = true
        case "phone":
          model.phoneCompanion.panelSelection = 0
          model.phoneCompanion.isPanelPresented = true
        case "plugins":
          model.pluginManager.present()
        case "assistant":
          model.deepSeekHarness.openSettings()
        default:
          return ["ok": false, "error": "unknown settings panel: \(panel)"]
        }
        return ["ok": true, "openedPanel": panel]
      default:
        return ["ok": false, "error": "unknown system_settings action: \(act)"]
      }

    default:
      return ["ok": false, "error": "unknown tool action: \(action)"]
    }
  }

  @MainActor
  private func buildStateSnapshot(model: AppModel, includeItems: Bool, includeApps: Bool) -> [String: Any] {
    var playback: [String: Any] = [
      "presented": model.playbackPresented,
      "title": model.playbackTitle,
      "source": model.playingItem?.source ?? "",
      "isLive": model.isLiveBroadcastPlayback,
      "paused": model.paused,
      "elapsed": Int(model.elapsed),
      "duration": Int(model.duration),
      "rate": model.playbackRate,
      "volumePercent": Int(round(model.playbackVolume * 100)),
      "hasEpisodes": model.hasInPlayerEpisodes,
      "episodeCount": model.detailShelf.currentEpisodes.count,
      "hasQualityMenu": model.hasBilibiliQualityMenu,
      "currentQuality": model.bilibiliActualQualityTitle,
    ]
    if model.hasBilibiliQualityMenu {
      playback["qualities"] = model.bilibiliQualityOptions.map { ["id": $0.id, "title": $0.title, "available": $0.available] }
    }

    var state: [String: Any] = [
      "ok": true,
      "section": model.section.rawValue,
      "activePlugin": model.activePlugin?.id ?? "",
      "activePluginTitle": model.activePlugin?.title ?? "",
      "search": model.search,
      "loading": model.loading,
      "appearance": model.appearance.rawValue,
      "loudnessEqualization": model.loudnessEqualization,
      "playback": playback,
      "plugins": model.plugins.map { ["id": $0.id, "title": $0.title] },
    ]
    if includeItems {
      state["visibleItemCount"] = model.visibleItems.count
      state["visibleItems"] = model.visibleItems.prefix(20).enumerated().map { idx, item in
        ["index": idx + 1, "title": item.title, "subtitle": item.subtitle]
      }
    }
    if includeApps {
      state["installedApps"] = model.installedApps.prefix(80).map { ["name": $0.name, "bundleID": $0.bundleID] }
    }
    return state
  }
}
