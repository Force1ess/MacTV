import AppKit
import Foundation
import MTVCore
import Network
import Security

/// Strictly loopback-only (`127.0.0.1`, ephemeral port) HTTP/JSON bridge authenticated by a
/// per-launch 256-bit random Bearer token. Exposes 6 orthogonal, strictly validated, side-effect-safe
/// MacTV control actions to the embedded DeepSeek Harness Cordis plugin (`mactv-control`).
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
          self.sendJSON(connection, status: 413, body: ["ok": false, "code": "payload_too_large", "error": "payload too large"])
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
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    head += "Content-Type: application/json; charset=utf-8\r\n"
    head += "Content-Length: \(payload.count)\r\n"
    head += "Connection: close\r\n\r\n"
    var frame = Data(head.utf8)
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
      return (401, ["ok": false, "code": "unauthorized", "error": "unauthorized"])
    }
    guard req.method == "POST", req.path == "/tool" else {
      return (404, ["ok": false, "code": "not_found", "error": "not found"])
    }
    guard let model else {
      return (503, ["ok": false, "code": "unavailable", "error": "MacTV model unavailable"])
    }
    guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
          let action = obj["action"] as? String else {
      return (400, ["ok": false, "code": "invalid_json", "error": "invalid json payload"])
    }
    let args = (obj["arguments"] as? [String: Any]) ?? [:]
    let result = await executeTool(action: action, args: args, model: model)
    return (200, result)
  }

  // MARK: - 6 Orthogonal Tool Dispatchers (@MainActor AppModel)

  @MainActor
  func executeTool(action: String, args: [String: Any], model: AppModel) async -> [String: Any] {
    switch action {
    case "inspect":
      return await handleInspect(args: args, model: model)
    case "navigate":
      return await handleNavigate(args: args, model: model)
    case "content":
      return await handleContent(args: args, model: model)
    case "playback":
      return await handlePlayback(args: args, model: model)
    case "audio":
      return handleAudio(args: args, model: model)
    case "settings":
      return handleSettings(args: args, model: model)
    default:
      return ["ok": false, "code": "unknown_tool", "error": "未知工具操作：\(action)"]
    }
  }

  // MARK: - 1. mactv_inspect (Strictly Read-Only, Zero Side Effects)

  @MainActor
  private func handleInspect(args: [String: Any], model: AppModel) async -> [String: Any] {
    let scope = ((args["scope"] as? String) ?? "summary").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let filter = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    var playback: [String: Any] = [
      "playing": model.playbackPresented,
      "title": model.playbackPresented ? model.playbackTitle : "",
      "source": model.playbackPresented ? (model.playingItem?.source ?? "") : "",
      "isLive": model.isLiveBroadcastPlayback,
      "paused": model.paused,
      "elapsedSeconds": Int(model.elapsed),
      "durationSeconds": Int(model.duration),
      "rate": model.playbackRate,
      "volumePercent": Int(round(model.playbackVolume * 100)),
      "muted": model.playbackVolume <= 0.001,
    ]

    if scope == "playback" || scope == "all" {
      playback["hasEpisodes"] = model.hasInPlayerEpisodes
      playback["episodeGroups"] = model.detailShelf.groups.enumerated().map { idx, grp in
        ["index": idx + 1, "title": grp.title, "count": grp.episodes.count]
      }
      playback["episodes"] = model.detailShelf.currentEpisodes.prefix(30).enumerated().map { idx, ep in
        ["index": idx + 1, "title": ep.title, "playing": ep.id == model.playingItem?.id]
      }
      playback["hasQualityMenu"] = model.hasBilibiliQualityMenu
      playback["currentQuality"] = model.bilibiliActualQualityTitle
      if model.hasBilibiliQualityMenu {
        playback["qualities"] = model.bilibiliQualityOptions.map {
          ["id": $0.id, "title": $0.title, "available": $0.available, "active": model.bilibiliActualQuality == $0.id]
        }
      }
    }

    var result: [String: Any] = [
      "ok": true,
      "readOnly": true,
      "section": model.section.rawValue,
      "activePlugin": model.activePlugin?.id ?? "",
      "activePluginTitle": model.activePlugin?.title ?? "",
      "searchQuery": model.search,
      "loading": model.loading,
      "playback": playback,
      "plugins": model.plugins.map { ["id": $0.id, "title": $0.title] },
    ]

    if scope == "settings" || scope == "all" {
      result["settings"] = [
        "appearance": model.appearance.rawValue,
        "loudnessEqualization": model.loudnessEqualization,
        "voiceModel": model.deepSeekHarness.config.effectiveModel,
        "voiceProvider": model.deepSeekHarness.config.provider.rawValue,
      ]
    }

    if scope == "items" || scope == "all" || scope == "summary" {
      let limit = scope == "summary" ? 10 : 25
      let sourceItems = filter.isEmpty
        ? model.visibleItems
        : model.visibleItems.filter { $0.title.localizedCaseInsensitiveContains(filter) || $0.subtitle.localizedCaseInsensitiveContains(filter) }
      result["visibleItemCount"] = sourceItems.count
      result["visibleItems"] = sourceItems.prefix(limit).enumerated().map { idx, item in
        ["index": idx + 1, "title": item.title, "subtitle": item.subtitle]
      }
    }

    if scope == "apps" || scope == "all" {
      if model.installedApps.isEmpty {
        model.loadInstalledApps()
        try? await Task.sleep(for: .milliseconds(450))
      }
      let terms = Self.expandedAppTerms(for: filter)
      let apps = terms.isEmpty
        ? model.installedApps
        : model.installedApps.filter { app in
            let hay = "\(app.name) \(app.bundleID)".lowercased()
            return terms.contains { hay.contains($0) }
          }
      result["installedAppCount"] = apps.count
      result["installedApps"] = apps.prefix(60).map { ["name": $0.name, "bundleID": $0.bundleID] }
    }

    if scope == "channels" || scope == "all" {
      let channels = await ensureIPTVChannelsLoaded(model: model, allowNetwork: true)
      let normFilter = ChannelAliasNormalizer.normalize(filter)
      let matched = filter.isEmpty ? channels : channels.filter {
        $0.title.localizedCaseInsensitiveContains(filter)
          || $0.title.localizedCaseInsensitiveContains(normFilter)
          || $0.group.localizedCaseInsensitiveContains(filter)
      }
      result["channelGroups"] = Array(IPTVPlaylist.groups(in: channels).prefix(15))
      result["channelCount"] = matched.count
      result["channels"] = matched.prefix(40).map { ["title": $0.title, "group": $0.group] }
    }

    return result
  }

  // MARK: - 2. mactv_navigate (UI Routing, Feeds, Panels, View Actions)

  @MainActor
  private func handleNavigate(args: [String: Any], model: AppModel) async -> [String: Any] {
    let destRaw = ((args["destination"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let feedRaw = ((args["feed"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let panelRaw = ((args["panel"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let actRaw = ((args["action"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    // A. Pure UI actions (mutually exclusive with destination)
    if !actRaw.isEmpty, destRaw.isEmpty, panelRaw.isEmpty {
      switch actRaw {
      case "back":
        model.handle(.back)
      case "refresh":
        if model.section == .library { model.scanLibrary(forceFull: true) }
        else if model.section == .extensions { model.loadInstalledApps() }
        else if model.activePlugin != nil { model.loadModule() }
        else { model.navigate(model.section) }
      case "sidebar_open":
        model.openContextSidebar()
      case "sidebar_close":
        model.closeContextSidebar(restoreFocus: true)
      case "fullscreen_toggle":
        NSApp.keyWindow?.toggleFullScreen(nil)
      default:
        return [
          "ok": false,
          "code": "invalid_action",
          "error": "不支持的导航动作：\(actRaw)",
          "available": ["back", "refresh", "sidebar_open", "sidebar_close", "fullscreen_toggle"],
        ]
      }
      return ["ok": true, "changed": true, "action": actRaw, "section": model.section.rawValue]
    }

    // B. Settings panel routing (validate BEFORE mutating)
    if !panelRaw.isEmpty {
      let validPanels = ["wifi", "bluetooth", "accounts", "phone", "plugins", "assistant"]
      guard validPanels.contains(panelRaw) else {
        return ["ok": false, "code": "invalid_panel", "error": "不支持的设置面板：\(panelRaw)", "available": validPanels]
      }
      if model.playbackPresented { model.stopPlayback() }
      model.closeContextSidebar(restoreFocus: false)
      model.navigate(.settings)
      switch panelRaw {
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
      default: break
      }
      return ["ok": true, "changed": true, "section": "settings", "panel": panelRaw]
    }

    // C. Destination routing (validate destination AND optional feed BEFORE mutating!)
    if !destRaw.isEmpty {
      let pluginMap: [String: String] = [
        "iptv": "mtv.iptv",
        "tv": "mtv.iptv",
        "youtube": "mtv.youtube",
        "netease": "mtv.netease",
        "moonlight": "mtv.moonlight",
        "retroarch": "mtv.retroarch",
        "photos": "community.gallery",
        "gallery": "community.gallery",
        "music": "community.music",
        "quark": "mtv.quark",
      ]
      let validTabs = ["home", "library", "bilibili", "apps", "extensions", "settings"]
      let resolvedPluginID = pluginMap[destRaw] ?? (destRaw == "bilibili" ? "mtv.bilibili" : nil)

      // Validate destination first
      if !validTabs.contains(destRaw), pluginMap[destRaw] == nil {
        return [
          "ok": false,
          "code": "invalid_destination",
          "error": "未知目标页面：\(destRaw)",
          "available": ["home", "library", "bilibili", "quark", "apps", "settings", "iptv", "youtube", "netease", "moonlight", "retroarch", "photos", "music"],
        ]
      }
      if let pid = pluginMap[destRaw], model.plugins.first(where: { $0.id == pid }) == nil {
        return ["ok": false, "code": "plugin_unavailable", "error": "插件未启用或未安装：\(destRaw)", "available": model.plugins.map(\.id)]
      }

      // Pre-validate feed if supplied alongside destination
      if !feedRaw.isEmpty, let pid = resolvedPluginID, !isValidFeed(feedRaw, forPluginID: pid) {
        return [
          "ok": false,
          "code": "invalid_feed",
          "error": "不支持的分类或排序：\(feedRaw)",
          "available": validFeeds(forPluginID: pid),
        ]
      }

      // Safe to mutate now
      if model.playbackPresented && resolvedPluginID != "mtv.iptv" {
        model.stopPlayback()
      }
      model.closeContextSidebar(restoreFocus: false)

      if let pid = pluginMap[destRaw], let plugin = model.plugins.first(where: { $0.id == pid }) {
        model.focusFirstModuleItemOnLoad = true
        model.openModule(plugin)
      } else {
        switch destRaw {
        case "home": model.navigate(.home)
        case "library": model.navigate(.library)
        case "bilibili": model.navigate(.bilibili)
        case "apps", "extensions": model.navigate(.extensions)
        case "settings": model.navigate(.settings)
        default: break
        }
      }

      var response: [String: Any] = [
        "ok": true,
        "changed": true,
        "destination": destRaw,
        "section": model.section.rawValue,
        "activePlugin": model.activePlugin?.id ?? "",
      ]

      if !feedRaw.isEmpty, let pid = resolvedPluginID {
        let feedRes = applyFeed(feedRaw, pluginID: pid, model: model)
        if let applied = feedRes["feed"] { response["feed"] = applied }
        if let sort = feedRes["sort"] { response["sort"] = sort }
      }
      return response
    }

    // D. Feed switch in current active plugin
    if !feedRaw.isEmpty {
      guard let pid = model.activePlugin?.id else {
        return ["ok": false, "code": "no_active_platform", "error": "当前不在支持分类切换的平台页面，请同时指定 destination（如 bilibili/youtube/netease/quark）"]
      }
      guard isValidFeed(feedRaw, forPluginID: pid) else {
        return ["ok": false, "code": "invalid_feed", "error": "当前平台不支持分类：\(feedRaw)", "available": validFeeds(forPluginID: pid)]
      }
      model.closeContextSidebar(restoreFocus: false)
      return applyFeed(feedRaw, pluginID: pid, model: model)
    }

    return ["ok": false, "code": "missing_argument", "error": "请指定 destination、feed、panel 或 action"]
  }

  private func validFeeds(forPluginID pid: String) -> [String] {
    switch pid {
    case "mtv.bilibili": return ["home", "popular", "ranking", "dynamic", "favorites", "watchlater"]
    case "mtv.youtube": return ["home", "subscriptions", "trending", "music", "gaming", "news", "movies"]
    case "mtv.netease": return ["daily", "liked", "hot", "new", "soaring", "original"]
    case "mtv.quark": return ["name", "date", "size"]
    default: return []
    }
  }

  private func isValidFeed(_ feedRaw: String, forPluginID pid: String) -> Bool {
    switch pid {
    case "mtv.bilibili":
      return ["home", "推荐", "recommended", "popular", "热门", "ranking", "排行榜", "dynamic", "动态", "favorites", "收藏", "watchlater", "watch_later", "稍后再看"].contains(feedRaw)
    case "mtv.youtube":
      return ["home", "推荐", "recommended", "subscriptions", "订阅", "trending", "热门", "music", "音乐", "gaming", "游戏", "news", "新闻", "movies", "电影"].contains(feedRaw)
    case "mtv.netease":
      return ["daily", "每日推荐", "liked", "我喜欢的音乐", "hot", "热歌榜", "new", "新歌榜", "soaring", "飙升榜", "original", "原创榜"].contains(feedRaw)
    case "mtv.quark":
      return ["name", "名称", "date", "modified", "修改日期", "size", "文件大小"].contains(feedRaw)
    default:
      return false
    }
  }

  @MainActor
  private func applyFeed(_ feedRaw: String, pluginID pid: String, model: AppModel) -> [String: Any] {
    if pid == "mtv.youtube" {
      let map: [String: YouTubeChannelFeed] = [
        "home": .home, "推荐": .home, "recommended": .home,
        "subscriptions": .subscriptions, "订阅": .subscriptions,
        "trending": .trending, "热门": .trending,
        "music": .music, "音乐": .music,
        "gaming": .gaming, "游戏": .gaming,
        "news": .news, "新闻": .news,
        "movies": .movies, "电影": .movies,
      ]
      guard let feed = map[feedRaw] else { return ["ok": false, "code": "invalid_feed", "error": "不支持的 YouTube 分类：\(feedRaw)"] }
      model.selectYouTubeFeed(feed)
      return ["ok": true, "changed": true, "platform": "youtube", "feed": feed.title]
    }
    if pid == "mtv.bilibili" {
      let map: [String: BilibiliChannel] = [
        "home": .home, "推荐": .home, "recommended": .home,
        "popular": .popular, "热门": .popular,
        "ranking": .ranking, "排行榜": .ranking,
        "dynamic": .dynamic, "动态": .dynamic,
        "favorites": .favorites, "收藏": .favorites,
        "watchlater": .watchLater, "watch_later": .watchLater, "稍后再看": .watchLater,
      ]
      guard let ch = map[feedRaw], let idx = BilibiliChannel.allCases.firstIndex(of: ch) else {
        return ["ok": false, "code": "invalid_feed", "error": "不支持的哔哩哔哩分类：\(feedRaw)"]
      }
      model.focusFirstModuleItemOnLoad = true
      model.selectBilibiliChannel(at: idx, openSearchIfEmpty: false)
      return ["ok": true, "changed": true, "platform": "bilibili", "feed": ch.title]
    }
    if pid == "mtv.netease" {
      if feedRaw == "daily" || feedRaw == "每日推荐" {
        model.selectNetEasePersonalFeed("daily")
        return ["ok": true, "changed": true, "platform": "netease", "feed": "每日推荐"]
      }
      if feedRaw == "liked" || feedRaw == "我喜欢的音乐" {
        model.selectNetEasePersonalFeed("liked")
        return ["ok": true, "changed": true, "platform": "netease", "feed": "我喜欢的音乐"]
      }
      let map: [String: NetEaseChart] = [
        "hot": .hot, "热歌榜": .hot,
        "new": .newSongs, "新歌榜": .newSongs,
        "soaring": .soaring, "飙升榜": .soaring,
        "original": .original, "原创榜": .original,
      ]
      guard let chart = map[feedRaw] else { return ["ok": false, "code": "invalid_feed", "error": "不支持的网易云榜单：\(feedRaw)"] }
      model.selectNetEaseChart(chart)
      return ["ok": true, "changed": true, "platform": "netease", "feed": chart.title]
    }
    if pid == "mtv.quark" {
      let map: [String: QuarkSortField] = [
        "name": .name, "名称": .name,
        "date": .date, "modified": .date, "修改日期": .date,
        "size": .size, "文件大小": .size,
      ]
      guard let field = map[feedRaw] else { return ["ok": false, "code": "invalid_feed", "error": "不支持的夸克排序：\(feedRaw)"] }
      model.selectQuarkSortField(field)
      return ["ok": true, "changed": true, "platform": "quark", "sort": field.title, "ascending": model.quarkSortAscending]
    }
    return ["ok": false, "code": "unsupported_platform", "error": "当前页面不支持切换分类"]
  }

  // MARK: - 3. mactv_content (Search, Play Item, Live Channel, Launch App)

  @MainActor
  private func handleContent(args: [String: Any], model: AppModel) async -> [String: Any] {
    guard let act = (args["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !act.isEmpty else {
      return ["ok": false, "code": "missing_action", "error": "缺少 content action"]
    }

    switch act {
    case "search":
      guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
        return ["ok": false, "code": "missing_query", "error": "请提供搜索关键词"]
      }
      let scope = ((args["scope"] as? String) ?? "current").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let autoPlay = (args["autoPlay"] as? Bool) ?? false

      if scope == "iptv" {
        let channels = await ensureIPTVChannelsLoaded(model: model, allowNetwork: true)
        let normQ = ChannelAliasNormalizer.normalize(query)
        let matches = channels.filter {
          $0.title.localizedCaseInsensitiveContains(query)
            || $0.title.localizedCaseInsensitiveContains(normQ)
            || $0.group.localizedCaseInsensitiveContains(query)
        }
        if autoPlay, let first = matches.first {
          return await playChannelRecord(first, model: model)
        }
        return [
          "ok": true,
          "scope": "iptv",
          "query": query,
          "count": matches.count,
          "channels": matches.prefix(15).map { ["title": $0.title, "group": $0.group] },
        ]
      }

      let validScopes = ["current", "library", "bilibili", "quark", "youtube", "netease"]
      guard validScopes.contains(scope) else {
        return ["ok": false, "code": "invalid_scope", "error": "不支持的搜索范围：\(scope)", "available": validScopes + ["iptv"]]
      }

      if model.playbackPresented { model.stopPlayback() }
      model.closeContextSidebar(restoreFocus: false)

      switch scope {
      case "library":
        model.navigate(.library)
        model.search = query
        model.rebuildFocus()
        if model.visibleItems.isEmpty {
          // Try matching original filename/path (e.g. English folder name like "Dexter" whose TMDB title is Chinese)
          if let pathMatch = model.library.first(where: {
            ($0.reference?.localizedCaseInsensitiveContains(query) ?? false)
              || ($0.url?.localizedCaseInsensitiveContains(query) ?? false)
              || $0.title.localizedCaseInsensitiveContains(query)
          }) {
            let localizedTitle = pathMatch.localMetadata?.seriesTitle ?? pathMatch.title
            if !localizedTitle.isEmpty {
              model.search = localizedTitle
              model.rebuildFocus()
            }
          }
        }
      case "bilibili":
        model.navigate(.bilibili)
        model.search = query
        model.focusFirstModuleItemOnLoad = true
        model.loadModule(action: "search", input: ["query": query])
      case "quark":
        if let p = model.plugins.first(where: { $0.id == "mtv.quark" }) {
          if model.activePlugin?.id != p.id { model.openModule(p) }
          model.search = query
          model.focusFirstModuleItemOnLoad = true
          model.loadModule(action: "search", input: ["query": query])
        }
      case "youtube":
        if let p = model.plugins.first(where: { $0.id == "mtv.youtube" }) {
          if model.activePlugin?.id != p.id { model.openModule(p) }
          model.search = query
          model.focusFirstModuleItemOnLoad = true
          model.loadYouTube(query: query)
        }
      case "netease":
        if let p = model.plugins.first(where: { $0.id == "mtv.netease" }) {
          if model.activePlugin?.id != p.id { model.openModule(p) }
          model.search = query
          model.focusFirstModuleItemOnLoad = true
          model.loadNetEase(query: query)
        }
      default: // current
        model.search = query
        if let pid = model.activePlugin?.id {
          model.focusFirstModuleItemOnLoad = true
          if pid == "mtv.youtube" { model.loadYouTube(query: query) }
          else if pid == "mtv.netease" { model.loadNetEase(query: query) }
          else if pid == "mtv.retroarch" { model.loadRetroArch(query: query) }
          else { model.loadModule(action: "search", input: ["query": query]) }
        } else {
          model.navigate(.library)
          model.search = query
          model.rebuildFocus()
        }
      }

      // Wait briefly (up to 4.5s) for async search results to arrive
      for _ in 0..<22 {
        if !model.loading { break }
        try? await Task.sleep(for: .milliseconds(200))
      }

      let items = model.visibleItems
      if autoPlay, let first = items.first {
        model.selectContent(first)
        return [
          "ok": true,
          "changed": true,
          "query": query,
          "scope": scope,
          "autoPlayed": first.title,
          "count": items.count,
        ]
      }
      return [
        "ok": true,
        "changed": true,
        "query": query,
        "scope": scope,
        "count": items.count,
        "items": items.prefix(10).enumerated().map { idx, item in
          ["index": idx + 1, "title": item.title, "subtitle": item.subtitle]
        },
      ]

    case "play_item":
      let items = model.visibleItems
      guard !items.isEmpty else {
        return ["ok": false, "code": "empty_list", "error": "当前页面没有可播放的条目"]
      }
      var chosen: MediaItem?
      if let idx = (args["index"] as? NSNumber)?.intValue {
        guard idx >= 1, idx <= items.count else {
          return ["ok": false, "code": "index_out_of_range", "error": "序号超出范围（当前共 \(items.count) 项）", "count": items.count]
        }
        chosen = items[idx - 1]
      } else if let q = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
        chosen = items.first(where: { $0.title.localizedCaseInsensitiveContains(q) })
        if chosen == nil {
          return [
            "ok": false,
            "code": "not_found",
            "error": "当前列表中未找到包含「\(q)」的内容",
            "candidates": items.prefix(8).enumerated().map { ["index": $0.offset + 1, "title": $0.element.title] },
          ]
        }
      } else {
        chosen = items.first
      }
      guard let item = chosen else {
        return ["ok": false, "code": "not_found", "error": "未找到可播放条目"]
      }
      model.selectContent(item)
      return ["ok": true, "changed": true, "playing": item.title, "source": item.source]

    case "play_channel":
      let rawQuery = ((args["query"] as? String) ?? (args["channel"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let normalized = ChannelAliasNormalizer.normalize(rawQuery.isEmpty ? "CCTV-1" : rawQuery)
      let channels = await ensureIPTVChannelsLoaded(model: model, allowNetwork: true)
      guard !channels.isEmpty else {
        return ["ok": false, "code": "channels_unavailable", "error": "直播频道列表尚未就绪"]
      }
      let normKey = IPTVPlaylist.normalizedChannelKey(normalized)
      let matched = channels.first(where: { $0.title.caseInsensitiveCompare(normalized) == .orderedSame })
        ?? channels.first(where: { IPTVPlaylist.normalizedChannelKey($0.title) == normKey })
        ?? channels.first(where: { $0.title.localizedCaseInsensitiveContains(normalized) })
        ?? (!rawQuery.isEmpty ? channels.first(where: { $0.title.localizedCaseInsensitiveContains(rawQuery) }) : nil)
      guard let ch = matched else {
        let suggestions = channels.prefix(8).map(\.title)
        return [
          "ok": false,
          "code": "channel_not_found",
          "error": "未找到直播频道：\(rawQuery.isEmpty ? normalized : rawQuery)",
          "candidates": suggestions,
        ]
      }
      return await playChannelRecord(ch, model: model)

    case "launch_app":
      guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
        return ["ok": false, "code": "missing_query", "error": "请指定要启动的应用或游戏名称"]
      }
      if model.installedApps.isEmpty {
        model.loadInstalledApps()
        try? await Task.sleep(for: .milliseconds(450))
      }
      let terms = Self.expandedAppTerms(for: query)
      let matched = model.installedApps.first { app in
        let hay = "\(app.name) \(app.bundleID)".lowercased()
        return terms.contains { hay.contains($0) }
      }
      guard let app = matched else {
        return [
          "ok": false,
          "code": "app_not_found",
          "error": "未找到已安装应用：\(query)",
          "candidates": model.installedApps.prefix(12).map(\.name),
        ]
      }
      model.launchInstalledApp(app)
      return ["ok": true, "changed": true, "launched": app.name, "bundleID": app.bundleID]

    default:
      return ["ok": false, "code": "invalid_action", "error": "不支持的 content action：\(act)"]
    }
  }

  // MARK: - 4. mactv_playback (Strictly Requires Active Playback — Zero Side Effects When Idle)

  @MainActor
  private func handlePlayback(args: [String: Any], model: AppModel) async -> [String: Any] {
    guard let act = (args["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !act.isEmpty else {
      return ["ok": false, "code": "missing_action", "error": "缺少 playback action"]
    }
    guard model.playbackPresented else {
      return ["ok": false, "code": "not_playing", "error": "当前没有正在播放的内容"]
    }

    switch act {
    case "toggle":
      model.playerCommand(1)
      return ["ok": true, "changed": true, "paused": model.paused, "title": model.playbackTitle]

    case "play":
      let wasPaused = model.paused
      if model.paused { model.playerCommand(1) }
      return ["ok": true, "changed": wasPaused, "paused": model.paused, "title": model.playbackTitle]

    case "pause":
      let wasPlaying = !model.paused
      if !model.paused { model.playerCommand(1) }
      return ["ok": true, "changed": wasPlaying, "paused": model.paused, "title": model.playbackTitle]

    case "stop":
      let stoppedTitle = model.playbackTitle
      model.stopPlayback()
      return ["ok": true, "changed": true, "stopped": true, "previousTitle": stoppedTitle]

    case "seek_by":
      guard !model.isLiveBroadcastPlayback else {
        return ["ok": false, "code": "unsupported_on_live", "error": "直播频道不支持快进或后退"]
      }
      guard let delta = (args["seconds"] as? NSNumber)?.doubleValue, delta.isFinite else {
        return ["ok": false, "code": "invalid_seconds", "error": "请提供有效的快进/后退秒数"]
      }
      let cur = model.player?.currentTime().seconds ?? model.elapsed
      let target = max(0, model.duration > 0 ? min(cur + delta, model.duration - 1) : (cur + delta))
      let ok = model.seekFromTimeline(target)
      return ["ok": ok, "changed": ok, "positionSeconds": Int(target), "deltaSeconds": Int(delta)]

    case "seek_to":
      guard !model.isLiveBroadcastPlayback else {
        return ["ok": false, "code": "unsupported_on_live", "error": "直播频道不支持跳转到指定时间"]
      }
      guard let sec = (args["seconds"] as? NSNumber)?.doubleValue, sec.isFinite, sec >= 0 else {
        return ["ok": false, "code": "invalid_seconds", "error": "请提供有效的目标秒数（>= 0）"]
      }
      let clamped = model.duration > 0 ? min(sec, max(0, model.duration - 1)) : sec
      let ok = model.seekFromTimeline(clamped)
      return ["ok": ok, "changed": ok, "positionSeconds": Int(clamped)]

    case "rate":
      guard !model.isLiveBroadcastPlayback else {
        return ["ok": false, "code": "unsupported_on_live", "error": "直播频道不支持调节倍速"]
      }
      guard let rate = (args["rate"] as? NSNumber)?.floatValue, rate.isFinite, rate >= 0.25, rate <= 4.0 else {
        return ["ok": false, "code": "invalid_rate", "error": "倍速需在 0.5～3.0 之间", "available": model.playbackRates]
      }
      let nearest = model.playbackRates.min(by: { abs($0 - rate) < abs($1 - rate) }) ?? 1.0
      model.applyPlaybackRate(nearest)
      return ["ok": true, "changed": true, "rate": nearest]

    case "episode":
      let dir = ((args["direction"] as? String) ?? "").lowercased()
      if dir == "next" {
        if let nextItem = model.adjacentVideo(1) {
          model.stepVideo(1)
          return ["ok": true, "changed": true, "direction": "next", "title": nextItem.title]
        }
        return ["ok": false, "code": "boundary", "error": "已经是最后一集/最后一个频道"]
      }
      if dir == "previous" {
        if let prevItem = model.adjacentVideo(-1) {
          model.stepVideo(-1)
          return ["ok": true, "changed": true, "direction": "previous", "title": prevItem.title]
        }
        return ["ok": false, "code": "boundary", "error": "已经是第一集/第一个频道"]
      }

      // Select specific episode/channel by index or value (validate before mutating group)
      var targetEpisodes = model.detailShelf.currentEpisodes
      var pendingGroupIdx: Int?
      if let groupQuery = (args["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !groupQuery.isEmpty {
        guard let gIdx = model.detailShelf.groups.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(groupQuery) }) else {
          return [
            "ok": false,
            "code": "group_not_found",
            "error": "未找到分组/季：\(groupQuery)",
            "available": model.detailShelf.groups.map(\.title),
          ]
        }
        pendingGroupIdx = gIdx
        targetEpisodes = model.detailShelf.groups[gIdx].episodes
      }

      guard !targetEpisodes.isEmpty else {
        return ["ok": false, "code": "no_episodes", "error": "当前播放内容没有选集或频道列表"]
      }

      var chosen: MediaItem?
      if let idx = (args["index"] as? NSNumber)?.intValue {
        guard idx >= 1, idx <= targetEpisodes.count else {
          return ["ok": false, "code": "index_out_of_range", "error": "选集序号超出范围（共 \(targetEpisodes.count) 集）", "count": targetEpisodes.count]
        }
        chosen = targetEpisodes[idx - 1]
      } else if let rawVal = (args["value"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawVal.isEmpty {
        let normVal = ChannelAliasNormalizer.normalize(rawVal)
        let normKey = IPTVPlaylist.normalizedChannelKey(normVal)
        chosen = targetEpisodes.first(where: { $0.title.localizedCaseInsensitiveContains(rawVal) })
          ?? targetEpisodes.first(where: { $0.title.localizedCaseInsensitiveContains(normVal) })
          ?? targetEpisodes.first(where: { IPTVPlaylist.normalizedChannelKey($0.title) == normKey })
      }
      guard let target = chosen else {
        return [
          "ok": false,
          "code": "episode_not_found",
          "error": "未找到对应的集数或频道",
          "available": targetEpisodes.prefix(12).enumerated().map { ["index": $0.offset + 1, "title": $0.element.title] },
        ]
      }
      if let gIdx = pendingGroupIdx { model.detailShelf.selectGroup(gIdx) }
      model.selectInPlayerEpisode(target)
      return ["ok": true, "changed": true, "selected": target.title]

    case "quality":
      guard model.hasBilibiliQualityMenu else {
        return ["ok": false, "code": "quality_unsupported", "error": "当前片源不支持在线切换清晰度"]
      }
      let opts: [[String: Any]] = model.bilibiliQualityOptions.enumerated().map { idx, opt in
        ["index": idx + 1, "id": opt.id, "title": opt.title, "available": opt.available, "active": model.bilibiliActualQuality == opt.id]
      }
      let target = ((args["value"] as? String) ?? "auto").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if target == "auto" || target == "自动" {
        model.choosePlaybackQuality(0)
        return ["ok": true, "changed": true, "selected": "自动"]
      }
      if target == "highest" || target == "最高" || target == "最高清晰度" || target == "最佳" {
        if let bestIdx = model.bilibiliQualityOptions.firstIndex(where: { $0.available }) {
          model.choosePlaybackQuality(bestIdx + 1)
          return ["ok": true, "changed": true, "selected": model.bilibiliQualityOptions[bestIdx].title]
        }
      }
      if let matchIdx = model.bilibiliQualityOptions.firstIndex(where: { opt in
        opt.available && (String(opt.id) == target || opt.title.lowercased().contains(target))
      }) {
        model.choosePlaybackQuality(matchIdx + 1)
        return ["ok": true, "changed": true, "selected": model.bilibiliQualityOptions[matchIdx].title]
      }
      return ["ok": false, "code": "quality_unavailable", "error": "未找到可用的清晰度档位：\(target)", "available": opts]

    case "audio_track", "subtitle":
      let isSub = act == "subtitle"
      model.playerCommand(isSub ? 4 : 3)
      for _ in 0..<12 {
        if !model.playbackTracks.loading { break }
        try? await Task.sleep(for: .milliseconds(120))
      }
      let options = model.playbackTracks.options
      guard !options.isEmpty else {
        model.playbackTracks.close(notify: false)
        return ["ok": false, "code": "tracks_unavailable", "error": isSub ? "当前视频没有可切换字幕" : "当前视频没有可切换音轨"]
      }
      let val = ((args["value"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if isSub, ["off", "关闭", "关", "none"].contains(val.lowercased()) {
        if let offIdx = options.firstIndex(where: { $0.trackID == 0 || $0.title.contains("关闭") || $0.title.lowercased().contains("off") }) {
          model.playbackTracks.selection = offIdx
          model.playbackTracks.activate()
          return ["ok": true, "changed": true, "subtitle": "off"]
        }
        model.playbackTracks.close(notify: false)
        return ["ok": false, "code": "not_found", "error": "未找到关闭字幕选项"]
      }
      var chosenIdx: Int?
      if let idx = (args["index"] as? NSNumber)?.intValue, idx >= 1, idx <= options.count {
        chosenIdx = idx - 1
      } else if !val.isEmpty {
        chosenIdx = options.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(val) })
      }
      guard let idx = chosenIdx else {
        let list = options.enumerated().map { ["index": $0.offset + 1, "title": $0.element.title] }
        model.playbackTracks.close(notify: false)
        return ["ok": false, "code": "track_not_found", "error": "未找到匹配轨道", "available": list]
      }
      let title = options[idx].title
      model.playbackTracks.selection = idx
      model.playbackTracks.activate()
      return ["ok": true, "changed": true, "selected": title]

    default:
      return ["ok": false, "code": "invalid_action", "error": "不支持的 playback action：\(act)"]
    }
  }

  // MARK: - 5. mactv_audio (Independent Volume & Mute)

  @MainActor
  private func handleAudio(args: [String: Any], model: AppModel) -> [String: Any] {
    guard let act = (args["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !act.isEmpty else {
      return ["ok": false, "code": "missing_action", "error": "缺少 audio action"]
    }
    let beforePct = Int(round(model.playbackVolume * 100))
    model.deepSeekHarness.markUserMutatedVolume()

    switch act {
    case "set":
      guard let pct = (args["percent"] as? NSNumber)?.floatValue, pct.isFinite else {
        return ["ok": false, "code": "invalid_percent", "error": "请提供有效的音量百分比（0～200）"]
      }
      let clamped = min(max(pct, 0), 200)
      model.setPlaybackVolume(clamped / 100.0)
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    case "up":
      let step = abs((args["step"] as? NSNumber)?.floatValue ?? 15) / 100.0
      model.adjustPlaybackVolumeWithHUD(step)
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    case "down":
      let step = abs((args["step"] as? NSNumber)?.floatValue ?? 15) / 100.0
      model.adjustPlaybackVolumeWithHUD(-step)
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    case "mute":
      if model.playbackVolume > 0 { model.togglePlaybackMute() }
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    case "unmute":
      if model.playbackVolume == 0 { model.togglePlaybackMute() }
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    case "toggle_mute":
      model.togglePlaybackMute()
      let afterPct = Int(round(model.playbackVolume * 100))
      return ["ok": true, "changed": afterPct != beforePct, "beforePercent": beforePct, "volumePercent": afterPct, "muted": afterPct == 0]
    default:
      return ["ok": false, "code": "invalid_action", "error": "不支持的 audio action：\(act)"]
    }
  }

  // MARK: - 6. mactv_settings (Preferences & Library Maintenance)

  @MainActor
  private func handleSettings(args: [String: Any], model: AppModel) -> [String: Any] {
    guard let act = (args["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !act.isEmpty else {
      return ["ok": false, "code": "missing_action", "error": "缺少 settings action"]
    }
    switch act {
    case "appearance":
      guard let raw = (args["value"] as? String)?.lowercased(),
            let mode = TVAppearance(rawValue: raw) else {
        return ["ok": false, "code": "invalid_appearance", "error": "外观模式仅支持 system/dark/light", "available": ["system", "dark", "light"]]
      }
      let before = model.appearance.rawValue
      model.appearance = mode
      UserDefaults.standard.set(mode.rawValue, forKey: "mtv.appearance")
      return ["ok": true, "changed": before != mode.rawValue, "before": before, "appearance": mode.rawValue]

    case "loudness":
      let before = model.loudnessEqualization
      let enabled = (args["enabled"] as? Bool) ?? !before
      model.loudnessEqualization = enabled
      UserDefaults.standard.set(enabled, forKey: "mtv.audio.loudnessEqualization")
      return ["ok": true, "changed": before != enabled, "before": before, "loudnessEqualization": enabled]

    case "scan_library":
      model.scanLibrary(forceFull: false)
      return ["ok": true, "changed": true, "scanning": true]

    default:
      return ["ok": false, "code": "invalid_action", "error": "不支持的 settings action：\(act)"]
    }
  }

  // MARK: - Shared Helpers

  @MainActor
  private func ensureIPTVChannelsLoaded(model: AppModel, allowNetwork: Bool) async -> [IPTVChannel] {
    if !model.iptvChannels.isEmpty { return model.iptvChannels }
    let sourceID = model.iptvSelectedSourceID
    let cached = IPTVService.loadCachedChannels(sourceID: sourceID)
    if !cached.isEmpty {
      model.iptvChannels = cached
      model.iptvLoadedSourceID = sourceID
      return cached
    }
    guard allowNetwork,
          let src = IPTVService.allSources().first(where: { $0.id == sourceID }) ?? IPTVService.allSources().first else {
      return []
    }
    if let fetched = try? await IPTVService.fetchChannels(source: src), !fetched.isEmpty {
      model.iptvChannels = fetched
      model.iptvLoadedSourceID = src.id
      return fetched
    }
    return []
  }

  private static func expandedAppTerms(for rawQuery: String) -> [String] {
    let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return [] }
    let aliases: [String: [String]] = [
      "王国之泪": ["zelda", "tears of the kingdom"],
      "塞尔达": ["zelda", "tears of the kingdom"],
      "谷歌浏览器": ["chrome"],
      "浏览器": ["chrome", "safari"],
      "访达": ["finder"],
      "网易云": ["netease"],
    ]
    var terms = [q.lowercased()]
    for (zh, enList) in aliases where q.contains(zh) {
      terms.append(contentsOf: enList)
    }
    return terms
  }

  @MainActor
  private func playChannelRecord(_ ch: IPTVChannel, model: AppModel) async -> [String: Any] {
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
    for _ in 0..<16 {
      if model.playbackPresented && !model.playbackTitle.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return [
      "ok": true,
      "changed": true,
      "playingChannel": ch.title,
      "playbackPresented": model.playbackPresented,
      "playbackTitle": model.playbackTitle,
      "group": ch.group,
    ]
  }
}
