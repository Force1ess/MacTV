import AppKit
import AVFoundation
import Foundation
import MTVCore

extension AppModel {
  var isMoonlightModule: Bool { section == .bilibili && activePlugin?.id == "mtv.moonlight" }
  var isIPTVModule: Bool { section == .bilibili && activePlugin?.id == "mtv.iptv" }
  var isYouTubeModule: Bool { section == .bilibili && activePlugin?.id == "mtv.youtube" }
  var isNetEaseModule: Bool { section == .bilibili && activePlugin?.id == "mtv.netease" }

  // MARK: - Moonlight Game Streaming

  func loadMoonlight() {
    moonlightHosts = MoonlightService.loadHosts()
    if moonlightSelectedHost.isEmpty, let first = moonlightHosts.first {
      moonlightSelectedHost = first.host
    }
    loadTask?.cancel()
    let generation = UUID()
    moduleGeneration = generation
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    moduleNextPage = nil
    loading = true

    let selectedHost = moonlightSelectedHost
    let hasApp = MoonlightService.discoverApp() != nil
    loadTask = Task {
      var cards: [MediaItem] = []
      var noteMessage: String?

      if !selectedHost.isEmpty && hasApp {
        let res = await MoonlightService.listApps(host: selectedHost)
        noteMessage = res.note
        for (idx, appName) in res.apps.enumerated() {
          cards.append(MediaItem(
            id: "moonlight:app:\(selectedHost):\(idx):\(appName)",
            title: appName,
            subtitle: "\(selectedHost) · \(moonlightQuality.title)",
            overview: L("点击直接全屏串流此游戏"),
            source: "mtv.moonlight",
            reference: "stream:\(selectedHost)\n\(appName)",
            kind: .video
          ))
        }
      }

      // Always offer quick action cards for pairing/launching Moonlight or adding a host
      cards.append(MediaItem(
        id: "moonlight:action:open",
        title: hasApp ? L("打开 Moonlight 客户端") : L("未安装 Moonlight.app"),
        subtitle: hasApp ? L("用于首次配对主机或直接选择游戏") : L("请先安装 /Applications/Moonlight.app"),
        overview: noteMessage ?? L("在 Windows 端运行 Sunshine 或 Apollo 后，打开 Moonlight 完成一次 PIN 码配对即可直接串流。"),
        source: "mtv.moonlight",
        reference: "action:open",
        kind: .video
      ))
      cards.append(MediaItem(
        id: "moonlight:action:add-host",
        title: L("添加串流主机 IP"),
        subtitle: selectedHost.isEmpty ? L("输入局域网 PC 地址（如 192.168.1.x）") : L("当前主机：\(selectedHost)"),
        overview: L("保存主机地址后，可在左侧侧边栏快速切换主机与画质。"),
        source: "mtv.moonlight",
        reference: "action:add-host",
        kind: .video
      ))

      guard moduleGeneration == generation else { return }
      loading = false
      online = cards
      if let noteMessage, !noteMessage.isEmpty, cards.count <= 2 {
        showToast(noteMessage)
      }
      rebuildFocus()
      if focusFirstModuleItemOnLoad && !visibleItems.isEmpty {
        focusFirstModuleItemOnLoad = false
        focus.select(row: mediaFocusOffset, column: 0)
      }
    }
  }

  func presentMoonlightHostInput() {
    textEntryTarget = .moonlightHost
    inputText = moonlightSelectedHost
    inputCursorOffset = inputText.count
    keyboardDraft = inputText
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }

  func addMoonlightHost(_ rawHost: String) {
    let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
    guard MoonlightCatalog.isValidHost(trimmed) else {
      showToast(L("主机地址格式无效"))
      return
    }
    var hosts = MoonlightService.loadHosts()
    if !hosts.contains(where: { $0.host.caseInsensitiveCompare(trimmed) == .orderedSame }) {
      hosts.insert(MoonlightHostConfig(host: trimmed), at: 0)
      MoonlightService.saveHosts(hosts)
    }
    moonlightHosts = hosts
    moonlightSelectedHost = trimmed
    if isMoonlightModule { loadMoonlight() }
  }

  func selectMoonlightHost(_ host: String) {
    moonlightSelectedHost = host
    if isMoonlightModule { loadMoonlight() }
  }

  func removeMoonlightHost(_ host: String) {
    let remaining = MoonlightService.removeHost(host)
    moonlightHosts = remaining
    if moonlightSelectedHost.caseInsensitiveCompare(host) == .orderedSame {
      moonlightSelectedHost = remaining.first?.host ?? ""
    }
    showToast(L("已移除主机：\(host)"))
    if isMoonlightModule { loadMoonlight() }
  }

  func setMoonlightQuality(_ preset: MoonlightQualityPreset) {
    moonlightQuality = preset
    MoonlightService.saveQualityPreset(preset)
    if isMoonlightModule { loadMoonlight() }
  }

  func activateMoonlightItem(_ item: MediaItem) {
    guard let ref = item.reference else { return }
    if ref == "action:add-host" {
      presentMoonlightHostInput()
      return
    }
    if ref == "action:open" {
      openMoonlightClient()
      return
    }
    if ref.hasPrefix("stream:") {
      let payload = String(ref.dropFirst("stream:".count))
      let parts = payload.split(separator: "\n", maxSplits: 1).map(String.init)
      guard parts.count == 2,
            let bin = MoonlightService.executablePath(),
            let args = MoonlightCatalog.streamArguments(host: parts[0], app: parts[1], preset: moonlightQuality) else {
        openMoonlightClient()
        return
      }
      launchMoonlightProcess(executable: bin, arguments: args, title: parts[1])
    }
  }

  func openMoonlightClient() {
    guard let appURL = MoonlightService.discoverApp() else {
      showToast(L("未检测到 /Applications/Moonlight.app"))
      return
    }
    notice = nil
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: appURL, configuration: config) { [weak self] _, error in
      if let error {
        Task { @MainActor in self?.showToast(L("启动 Moonlight 失败：\(error.localizedDescription)")) }
      }
    }
  }

  private func launchMoonlightProcess(executable: String, arguments: [String], title: String) {
    showToast(L("正在串流：\(title)"))
    Task.detached(priority: .userInitiated) {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: executable)
      proc.arguments = arguments
      do {
        try proc.run()
        proc.waitUntilExit()
        await MainActor.run {
          NSApp.activate(ignoringOtherApps: true)
          NSApp.windows.first(where: { $0.identifier?.rawValue == "MTVMainWindow" })?.makeKeyAndOrderFront(nil)
        }
      } catch {
        await MainActor.run { [weak self] in
          self?.showToast(L("启动串流失败：\(error.localizedDescription)"))
        }
      }
    }
  }

  // MARK: - IPTV Live TV

  func loadIPTV(query: String = "", forceRefresh: Bool = false) {
    iptvSources = IPTVService.allSources()
    if !iptvSources.contains(where: { $0.id == iptvSelectedSourceID }), let first = iptvSources.first {
      iptvSelectedSourceID = first.id
    }
    guard let source = iptvSources.first(where: { $0.id == iptvSelectedSourceID }) else { return }

    if !forceRefresh, !iptvChannels.isEmpty, iptvLoadedSourceID == source.id {
      applyIPTVFilter(query: query)
      return
    }

    loadTask?.cancel()
    let generation = UUID()
    moduleGeneration = generation
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    moduleNextPage = nil
    online = []
    loading = true

    loadTask = Task {
      do {
        let channels = try await IPTVService.fetchChannels(source: source)
        guard moduleGeneration == generation else { return }
        iptvChannels = channels
        iptvLoadedSourceID = source.id
        IPTVService.prewarmChannels(channels, limit: 24)
        let groups = IPTVPlaylist.groups(in: channels)
        if !iptvSelectedGroup.isEmpty && iptvSelectedGroup != "__recent__" && !groups.contains(iptvSelectedGroup) {
          iptvSelectedGroup = ""
        }
        loading = false
        applyIPTVFilter(query: query)
      } catch {
        guard moduleGeneration == generation else { return }
        loading = false
        moduleLoadFailure = ModuleLoadFailure(pluginID: "mtv.iptv", action: "browse", input: [:], append: false, path: [], query: search, message: error.localizedDescription)
        rebuildFocus()
      }
    }
  }

  func applyIPTVFilter(query: String = "") {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let filtered: [IPTVChannel]
    if iptvSelectedGroup == "__recent__" {
      let recentOrder = iptvRecentTitles
      var matched: [IPTVChannel] = []
      for title in recentOrder {
        if let ch = iptvChannels.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }),
           q.isEmpty || ch.title.localizedCaseInsensitiveContains(q) || ch.group.localizedCaseInsensitiveContains(q) {
          matched.append(ch)
        }
      }
      filtered = matched
    } else {
      filtered = iptvChannels.filter { ch in
        let matchGroup = iptvSelectedGroup.isEmpty || ch.group == iptvSelectedGroup
        let matchQuery = q.isEmpty || ch.title.localizedCaseInsensitiveContains(q) || ch.group.localizedCaseInsensitiveContains(q)
        return matchGroup && matchQuery
      }
    }
    online = filtered.prefix(240).map { ch in
      MediaItem(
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
    }
    rebuildFocus()
    if focusFirstModuleItemOnLoad && !visibleItems.isEmpty {
      focusFirstModuleItemOnLoad = false
      focus.select(row: mediaFocusOffset, column: 0)
    }
  }

  func selectIPTVGroup(_ group: String) {
    iptvSelectedGroup = group
    applyIPTVFilter(query: search)
  }

  func selectIPTVSource(_ sourceID: String) {
    iptvSelectedSourceID = sourceID
    IPTVService.saveSelectedSourceID(sourceID)
    iptvSelectedGroup = ""
    loadIPTV(query: search, forceRefresh: true)
  }

  func presentIPTVSourceInput() {
    textEntryTarget = .iptvSourceURL
    inputText = "https://"
    inputCursorOffset = inputText.count
    keyboardDraft = inputText
    clearPinyin()
    keyboardSession = UUID()
    keyboardVisible = true
  }

  func addCustomIPTVSource(_ rawURL: String) {
    guard let added = IPTVService.addCustomSource(urlString: rawURL) else {
      showToast(L("请输入有效的 http:// 或 https:// M3U 直播源地址"))
      return
    }
    iptvSources = IPTVService.allSources()
    selectIPTVSource(added.id)
    showToast(L("已添加直播源：\(added.name)"))
  }

  func removeCustomIPTVSource(_ sourceID: String) {
    let updated = IPTVService.removeCustomSource(id: sourceID)
    iptvSources = updated
    if iptvSelectedSourceID == sourceID, let fallback = updated.first {
      selectIPTVSource(fallback.id)
    }
    showToast(L("已移除自定义直播源"))
  }

  func playIPTVChannel(_ item: MediaItem) {
    guard let raw = item.url ?? item.reference, let primaryURL = IPTVPlaylist.isValidSourceURL(raw) else {
      showToast(L("无效的直播流地址"))
      return
    }
    iptvRecentTitles = IPTVService.recordRecentChannel(title: item.title)
    let siblings = online.filter { $0.source == "mtv.iptv" }
    if siblings.count > 1 {
      let title = iptvSelectedGroup.isEmpty ? L("电视直播") : (iptvSelectedGroup == "__recent__" ? L("最近观看") : iptvSelectedGroup)
      detailShelf.configureSiblings(for: item, siblings: siblings, title: title)
    } else {
      detailShelf.reset()
    }
    // Pre-warm adjacent channels in the background so the next drawer switch is instant (<0.5s)
    if let curIdx = iptvChannels.firstIndex(where: { $0.id == item.id }) {
      let neighbors = [curIdx - 1, curIdx + 1, curIdx + 2]
        .filter { iptvChannels.indices.contains($0) }
        .map { iptvChannels[$0] }
      IPTVService.prewarmChannels(neighbors, limit: 3)
    }

    let scheduleNextStandby: () -> Void = {
      if let curIdx = siblings.firstIndex(where: { $0.id == item.id }) {
        let nextIdx = (curIdx + 1) % siblings.count
        if nextIdx != curIdx {
          self.prewarmStandbyLiveChannel(siblings[nextIdx], delayMS: 250)
        }
      }
    }

    let alreadyPlayingLive = player != nil && isLiveBroadcastPlayback
    if alreadyPlayingLive && hasStandbyLivePlayer(for: item.id) {
      switchLiveStreamInPlace(url: primaryURL, item: item)
      scheduleNextStandby()
      return
    }
    if let cached = IPTVService.cachedPlayableURL(for: item.id) {
      if alreadyPlayingLive {
        switchLiveStreamInPlace(url: cached, item: item)
      } else {
        startDirectStreamPlayback(url: cached, item: item, isLive: true)
      }
      scheduleNextStandby()
      return
    }

    let candidates = iptvChannels.first(where: { $0.id == item.id })?.candidateURLs ?? [primaryURL]
    if candidates.count <= 1 {
      IPTVService.storeResolvedURL(primaryURL, for: item.id)
      if alreadyPlayingLive {
        switchLiveStreamInPlace(url: primaryURL, item: item)
      } else {
        startDirectStreamPlayback(url: primaryURL, item: item, isLive: true)
      }
      return
    }

    let requestID = UUID()
    playbackRequestID = requestID
    if !alreadyPlayingLive {
      loading = true
      preparingPlayback = true
    }
    playbackResolveTask?.cancel()
    playbackResolveTask = Task {
      defer {
        if playbackRequestID == requestID {
          loading = false
          preparingPlayback = false
          playbackResolveTask = nil
        }
      }
      let resolved = await IPTVService.resolvePlayableURL(channelID: item.id, candidates: candidates) ?? primaryURL
      guard playbackRequestID == requestID, !Task.isCancelled else { return }
      if self.player != nil && self.isLiveBroadcastPlayback {
        self.switchLiveStreamInPlace(url: resolved, item: item)
      } else {
        self.startDirectStreamPlayback(url: resolved, item: item, isLive: true)
      }
      scheduleNextStandby()
    }
  }

  // MARK: - YouTube

  func loadYouTube(query: String = "") {
    loadTask?.cancel()
    let generation = UUID()
    moduleGeneration = generation
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    moduleNextPage = nil
    online = []
    loading = true

    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let feed = youtubeFeed
    let effectiveQuery = cleanQuery.isEmpty ? feed.searchQuery : cleanQuery

    loadTask = Task {
      do {
        let entries: [YouTubeVideoEntry]
        if cleanQuery.isEmpty && feed.requiresAccount && YouTubeService.isSignedIn() {
          entries = try await YouTubeService.fetchPersonalFeed(feed)
        } else {
          entries = try await YouTubeService.search(query: effectiveQuery, limit: 24)
        }
        guard moduleGeneration == generation else { return }
        loading = false
        online = entries.map { entry in
          MediaItem(
            id: "yt:\(entry.id)",
            title: entry.title,
            subtitle: entry.formattedSubtitle,
            overview: entry.channel,
            poster: entry.thumbnailURL.absoluteString,
            source: "mtv.youtube",
            reference: entry.id,
            kind: .video
          )
        }
        rebuildFocus()
        if !visibleItems.isEmpty && focus.row < mediaFocusOffset {
          focus.select(row: mediaFocusOffset, column: 0)
        }
      } catch {
        guard moduleGeneration == generation else { return }
        loading = false
        moduleLoadFailure = ModuleLoadFailure(pluginID: "mtv.youtube", action: "browse", input: [:], append: false, path: [], query: search, message: error.localizedDescription)
        rebuildFocus()
      }
    }
  }

  func selectYouTubeFeed(_ feed: YouTubeChannelFeed) {
    youtubeFeed = feed
    search = ""
    loadYouTube()
  }

  func playYouTubeVideo(_ item: MediaItem, fromBeginning: Bool = false) {
    guard let videoID = item.reference, YouTubeCatalog.isValidVideoID(videoID) else {
      showToast(L("无效的 YouTube 视频编号"))
      return
    }
    let siblings = online.filter { $0.source == "mtv.youtube" }
    if siblings.count > 1 {
      detailShelf.configureSiblings(for: item, siblings: siblings, title: search.isEmpty ? youtubeFeed.title : search)
    } else {
      detailShelf.reset()
    }
    let requestID = UUID()
    playbackRequestID = requestID
    loading = true
    preparingPlayback = true
    playbackResolveTask?.cancel()
    playbackResolveTask = Task {
      defer {
        if playbackRequestID == requestID {
          loading = false
          preparingPlayback = false
          playbackResolveTask = nil
        }
      }
      do {
        let streamURL = try await YouTubeService.resolveStreamURL(videoID: videoID)
        guard playbackRequestID == requestID, !Task.isCancelled else { return }
        startDirectStreamPlayback(url: streamURL, item: item, isLive: fromBeginning)
      } catch {
        guard playbackRequestID == requestID, !Task.isCancelled else { return }
        notice = error.localizedDescription
      }
    }
  }

  // MARK: - NetEase Cloud Music

  func loadNetEase(query: String = "") {
    loadTask?.cancel()
    let generation = UUID()
    moduleGeneration = generation
    moduleLoadFailure = nil
    moduleNeedsLogin = false
    moduleNextPage = nil
    online = []
    loading = true

    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let chart = neteaseChart
    let personal = neteasePersonalFeed

    loadTask = Task {
      do {
        let tracks: [NetEaseTrack]
        if !cleanQuery.isEmpty {
          tracks = try await NetEaseMusicService.search(query: cleanQuery, limit: 30)
        } else if personal == "daily" {
          tracks = try await NetEaseMusicService.fetchDailyRecommend()
        } else if personal == "liked" {
          tracks = try await NetEaseMusicService.fetchLikedSongs()
        } else {
          tracks = try await NetEaseMusicService.fetchChart(chart)
        }
        guard moduleGeneration == generation else { return }
        loading = false
        neteaseTracksCache = tracks
        applyNetEaseFilter()
      } catch {
        guard moduleGeneration == generation else { return }
        loading = false
        moduleLoadFailure = ModuleLoadFailure(pluginID: "mtv.netease", action: "browse", input: [:], append: false, path: [], query: search, message: error.localizedDescription)
        rebuildFocus()
      }
    }
  }

  func applyNetEaseFilter() {
    let visible = neteaseFreeOnly ? neteaseTracksCache.filter { !$0.isVIP } : neteaseTracksCache
    online = visible.map { track in
      MediaItem(
        id: "netease:\(track.id)",
        title: track.title,
        subtitle: track.formattedSubtitle,
        overview: track.album,
        poster: track.coverURL?.absoluteString,
        source: "mtv.netease",
        reference: track.id,
        kind: .audio
      )
    }
    rebuildFocus()
    if focusFirstModuleItemOnLoad && !visibleItems.isEmpty {
      focusFirstModuleItemOnLoad = false
      focus.select(row: mediaFocusOffset, column: 0)
    }
  }

  func toggleNetEaseFreeOnly() {
    neteaseFreeOnly.toggle()
    applyNetEaseFilter()
    showToast(neteaseFreeOnly ? L("已切换为仅显示可直听曲目") : L("已显示全部曲目"))
  }

  func selectNetEaseChart(_ chart: NetEaseChart) {
    neteasePersonalFeed = ""
    neteaseChart = chart
    search = ""
    focusFirstModuleItemOnLoad = true
    loadNetEase()
  }

  func selectNetEasePersonalFeed(_ feed: String) {
    neteasePersonalFeed = feed
    search = ""
    focusFirstModuleItemOnLoad = true
    loadNetEase()
  }

  func playNetEaseTrack(_ item: MediaItem, autoStepDirection: Int = 0, remainingAutoSkips: Int = 0) {
    guard let trackID = item.reference, NetEaseMusicCatalog.isValidTrackID(trackID) else {
      showToast(L("无效的网易云曲目编号"))
      return
    }
    let requestID = UUID()
    playbackRequestID = requestID
    loading = true
    Task { [weak self] in
      guard let self else { return }
      defer { if self.playbackRequestID == requestID { self.loading = false } }
      do {
        async let urlTask = NetEaseMusicService.resolveAudioURL(trackID: trackID)
        async let lyricTask = NetEaseMusicService.fetchLyrics(trackID: trackID)
        let streamURL = try await urlTask
        let lyrics = await lyricTask
        guard self.playbackRequestID == requestID else { return }
        let artworkURL = item.poster.flatMap(URL.init(string:))
        self.nativeMedia.systemVolumeScale = self.effectivePlaybackVolume
        self.nativeMedia.onStep = { [weak self] delta in
          self?.stepNetEaseTrack(delta)
        }
        let tracks = self.online.filter { $0.source == "mtv.netease" && $0.kind == .audio }
        let posLabel: String
        if let idx = tracks.firstIndex(where: { $0.id == item.id }) {
          posLabel = "第 \(idx + 1) / \(tracks.count) 首"
        } else {
          posLabel = ""
        }
        self.nativeMedia.openRemoteAudio(
          item,
          url: streamURL,
          headers: ["Referer": "https://music.163.com/"],
          artworkURL: artworkURL,
          lyrics: lyrics,
          queueLabel: posLabel
        )
      } catch {
        guard self.playbackRequestID == requestID else { return }
        if autoStepDirection != 0 && remainingAutoSkips > 0 {
          self.stepNetEaseTrack(autoStepDirection, fromItemID: item.id, remainingAutoSkips: remainingAutoSkips - 1)
        } else {
          self.showToast(error.localizedDescription)
        }
      }
    }
  }

  func stepNetEaseTrack(_ delta: Int, fromItemID: String? = nil, remainingAutoSkips: Int = 8) {
    let tracks = online.filter { $0.source == "mtv.netease" && $0.kind == .audio }
    guard !tracks.isEmpty else { return }
    let anchorID = fromItemID ?? nativeMedia.item?.id
    guard let anchorID, let idx = tracks.firstIndex(where: { $0.id == anchorID }) else { return }
    let step = delta >= 0 ? 1 : -1
    var candidateIdx = (idx + step + tracks.count) % tracks.count
    // Prefer non-VIP tracks when stepping/auto-advancing so continuous listening never stalls
    for _ in 0..<tracks.count {
      let cand = tracks[candidateIdx]
      let isVIP = cand.subtitle.hasSuffix("· VIP") || cand.subtitle == "VIP"
      if !isVIP || tracks.count == 1 {
        playNetEaseTrack(cand, autoStepDirection: step, remainingAutoSkips: remainingAutoSkips)
        return
      }
      candidateIdx = (candidateIdx + step + tracks.count) % tracks.count
    }
    playNetEaseTrack(tracks[(idx + step + tracks.count) % tracks.count])
  }

  // MARK: - Direct Native AVPlayer Stream Playback (IPTV & YouTube)

  func startDirectStreamPlayback(url: URL, item: MediaItem, isLive: Bool) {
    let asset = AVURLAsset(url: url, options: [
      "AVURLAssetHTTPHeaderFieldsKey": [
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
      ]
    ])
    startSelectedPlayback(
      url: url,
      item: item,
      engine: .system,
      asset: asset,
      fromBeginning: isLive,
      containerPlan: .standard,
      subtitleRestart: nil,
      moduleContinuation: nil
    )
    if isLive, let avPlayer = player {
      avPlayer.automaticallyWaitsToMinimizeStalling = false
      avPlayer.currentItem?.preferredForwardBufferDuration = 1.0
    }
  }

}
