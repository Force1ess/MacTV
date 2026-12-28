import AppKit
import CFNetwork
import Foundation
import MTVCore

enum SystemProxyResolver {
  static func httpProxyURLString() -> String? {
    guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
      return nil
    }
    if let enabled = settings[kCFNetworkProxiesHTTPEnable as String] as? Int, enabled == 1,
       let host = settings[kCFNetworkProxiesHTTPProxy as String] as? String, !host.isEmpty,
       let port = settings[kCFNetworkProxiesHTTPPort as String] as? Int, port > 0 {
      return "http://\(host):\(port)"
    }
    if let enabled = settings[kCFNetworkProxiesHTTPSEnable as String] as? Int, enabled == 1,
       let host = settings[kCFNetworkProxiesHTTPSProxy as String] as? String, !host.isEmpty,
       let port = settings[kCFNetworkProxiesHTTPSPort as String] as? Int, port > 0 {
      return "http://\(host):\(port)"
    }
    return nil
  }

  static func directSession(timeout: TimeInterval = 15) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = max(timeout, 30)
    return URLSession(configuration: config)
  }

  static func systemSession(timeout: TimeInterval = 15) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = max(timeout, 30)
    return URLSession(configuration: config)
  }
}

enum SubprocessRunner {
  struct Result: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: String
  }

  static func run(executable: String, arguments: [String], timeout: TimeInterval = 25) async throws -> Result {
    try await Task.detached(priority: .userInitiated) {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: executable)
      proc.arguments = arguments
      var env = ProcessInfo.processInfo.environment
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin"
      env["PATH"] = extraPath + ":" + (env["PATH"] ?? "/usr/bin:/bin")
      proc.environment = env

      let outPipe = Pipe()
      let errPipe = Pipe()
      proc.standardOutput = outPipe
      proc.standardError = errPipe

      try proc.run()

      let deadline = DispatchTime.now() + timeout
      let killItem = DispatchWorkItem {
        if proc.isRunning { proc.terminate() }
      }
      DispatchQueue.global().asyncAfter(deadline: deadline, execute: killItem)

      let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
      let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
      proc.waitUntilExit()
      killItem.cancel()

      return Result(
        exitCode: proc.terminationStatus,
        stdout: outData,
        stderr: String(decoding: errData, as: UTF8.self)
      )
    }.value
  }

  static func findExecutable(names: [String], extraPaths: [String] = []) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let dirs = extraPaths + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    let fm = FileManager.default
    for dir in dirs {
      for name in names {
        let candidate = dir.hasSuffix("/" + name) ? dir : (dir as NSString).appendingPathComponent(name)
        if fm.isExecutableFile(atPath: candidate) { return candidate }
      }
    }
    return nil
  }
}

// MARK: - Moonlight Game Streaming Service

enum MoonlightService {
  private static let hostsKey = "mtv.moonlight.hosts"
  private static let presetKey = "mtv.moonlight.quality"

  static func discoverApp() -> URL? {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MoonlightCatalog.bundleID) {
      return url
    }
    let fallback = URL(fileURLWithPath: "/Applications/Moonlight.app")
    return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
  }

  static func executablePath() -> String? {
    guard let app = discoverApp() else { return nil }
    let bin = app.appendingPathComponent("Contents/MacOS/Moonlight").path
    return FileManager.default.isExecutableFile(atPath: bin) ? bin : nil
  }

  static func loadHosts() -> [MoonlightHostConfig] {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let data = UserDefaults.standard.data(forKey: hostsKey),
          let decoded = try? JSONDecoder().decode([MoonlightHostConfig].self, from: data) else {
      return []
    }
    return decoded
  }

  static func saveHosts(_ hosts: [MoonlightHostConfig]) {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let data = try? JSONEncoder().encode(hosts) else { return }
    UserDefaults.standard.set(data, forKey: hostsKey)
  }

  @discardableResult
  static func removeHost(_ host: String) -> [MoonlightHostConfig] {
    var list = loadHosts()
    list.removeAll { $0.host.caseInsensitiveCompare(host) == .orderedSame }
    saveHosts(list)
    return list
  }

  static func loadQualityPreset() -> MoonlightQualityPreset {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let raw = UserDefaults.standard.string(forKey: presetKey),
          let preset = MoonlightQualityPreset(rawValue: raw) else {
      return .uhd60
    }
    return preset
  }

  static func saveQualityPreset(_ preset: MoonlightQualityPreset) {
    guard !CommandLine.arguments.contains("--ui-smoke") else { return }
    UserDefaults.standard.set(preset.rawValue, forKey: presetKey)
  }

  static func listApps(host: String) async -> (apps: [String], note: String?) {
    guard let bin = executablePath() else {
      return ([], L("未检测到 Moonlight.app，请先安装 Moonlight"))
    }
    guard let args = MoonlightCatalog.listArguments(host: host) else {
      return ([], L("无效的主机地址"))
    }
    do {
      let res = try await SubprocessRunner.run(executable: bin, arguments: args, timeout: 4)
      let combined = String(decoding: res.stdout, as: UTF8.self) + "\n" + res.stderr
      let apps = MoonlightCatalog.parseAppList(String(decoding: res.stdout, as: UTF8.self))
      if !apps.isEmpty { return (apps, nil) }
      if combined.localizedCaseInsensitiveContains("not paired") || combined.localizedCaseInsensitiveContains("pair") {
        return ([], L("主机尚未配对，请先点「打开 Moonlight 客户端」完成一次配对"))
      }
      if res.exitCode != 0 {
        return ([], L("未能连接到主机 \(host)，请确认 Sunshine / Apollo 已启动"))
      }
      return ([], nil)
    } catch {
      return ([], L("读取主机游戏列表失败：\(error.localizedDescription)"))
    }
  }
}

// MARK: - IPTV Live TV Service

enum IPTVService {
  private static let customSourcesKey = "mtv.iptv.customSources"
  private static let selectedSourceKey = "mtv.iptv.selectedSource"
  private static let recentTitlesKey = "mtv.iptv.recentTitles"

  static func allSources() -> [IPTVSourceConfig] {
    IPTVPlaylist.builtInSources + loadCustomSources()
  }

  static func loadCustomSources() -> [IPTVSourceConfig] {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let data = UserDefaults.standard.data(forKey: customSourcesKey),
          let decoded = try? JSONDecoder().decode([IPTVSourceConfig].self, from: data) else {
      return []
    }
    return decoded
  }

  static func addCustomSource(urlString: String, name: String? = nil) -> IPTVSourceConfig? {
    guard let url = IPTVPlaylist.isValidSourceURL(urlString) else { return nil }
    var list = loadCustomSources()
    let cleanTitle = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let title = cleanTitle.isEmpty ? (url.host ?? L("自定义直播源")) : cleanTitle
    let config = IPTVSourceConfig(id: "custom.\(UUID().uuidString.prefix(8))", name: title, url: url.absoluteString, isBuiltIn: false)
    list.removeAll { $0.url == config.url }
    list.insert(config, at: 0)
    if !CommandLine.arguments.contains("--ui-smoke"),
       let data = try? JSONEncoder().encode(list) {
      UserDefaults.standard.set(data, forKey: customSourcesKey)
    }
    return config
  }

  @discardableResult
  static func removeCustomSource(id: String) -> [IPTVSourceConfig] {
    var list = loadCustomSources()
    list.removeAll { $0.id == id }
    if !CommandLine.arguments.contains("--ui-smoke"),
       let data = try? JSONEncoder().encode(list) {
      UserDefaults.standard.set(data, forKey: customSourcesKey)
    }
    return allSources()
  }

  static func loadRecentChannelTitles() -> [String] {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let list = UserDefaults.standard.stringArray(forKey: recentTitlesKey) else {
      return []
    }
    return list
  }

  @discardableResult
  static func recordRecentChannel(title: String) -> [String] {
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return loadRecentChannelTitles() }
    var list = loadRecentChannelTitles()
    list.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
    list.insert(clean, at: 0)
    if list.count > 12 { list = Array(list.prefix(12)) }
    if !CommandLine.arguments.contains("--ui-smoke") {
      UserDefaults.standard.set(list, forKey: recentTitlesKey)
    }
    return list
  }

  static func selectedSourceID() -> String {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let saved = UserDefaults.standard.string(forKey: selectedSourceKey),
          allSources().contains(where: { $0.id == saved }) else {
      return IPTVPlaylist.builtInSources.first!.id
    }
    return saved
  }

  static func saveSelectedSourceID(_ id: String) {
    guard !CommandLine.arguments.contains("--ui-smoke") else { return }
    UserDefaults.standard.set(id, forKey: selectedSourceKey)
  }

  static func fetchChannels(source: IPTVSourceConfig) async throws -> [IPTVChannel] {
    guard let url = IPTVPlaylist.isValidSourceURL(source.url) else {
      throw MTVError.message(L("无效的 M3U 直播源地址"))
    }
    var req = URLRequest(url: url)
    req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
    let session = SystemProxyResolver.systemSession(timeout: 18)
    let (data, response) = try await session.data(for: req)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw MTVError.message(L("直播源请求失败（HTTP \(http.statusCode)）"))
    }
    let text = String(decoding: data, as: UTF8.self)
    let parsed = IPTVPlaylist.parseM3U(text, limit: 800)
    guard !parsed.isEmpty else {
      throw MTVError.message(L("该直播源未解析到可播放频道"))
    }
    return parsed
  }

  private static let cacheLock = NSLock()
  private static var resolvedURLCache: [String: URL] = [:]

  static func cachedPlayableURL(for channelID: String) -> URL? {
    cacheLock.lock(); defer { cacheLock.unlock() }
    return resolvedURLCache[channelID]
  }

  static func storeResolvedURL(_ url: URL, for channelID: String) {
    cacheLock.lock(); defer { cacheLock.unlock() }
    resolvedURLCache[channelID] = url
  }

  /// Concurrently races candidate URLs (first live HTTP 200 wins in ~50-150ms instead of sequential 3s timeouts).
  static func resolvePlayableURL(channelID: String? = nil, candidates: [URL]) async -> URL? {
    guard let first = candidates.first else { return nil }
    if let channelID, let cached = cachedPlayableURL(for: channelID) {
      return cached
    }
    if candidates.count == 1 {
      if let channelID { storeResolvedURL(first, for: channelID) }
      return first
    }
    let session = SystemProxyResolver.directSession(timeout: 2.2)
    let winner: URL? = await withTaskGroup(of: URL?.self) { group in
      for url in candidates.prefix(6) {
        group.addTask {
          var req = URLRequest(url: url)
          req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
          req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
          if let (data, response) = try? await session.data(for: req),
             let http = response as? HTTPURLResponse,
             (200...299).contains(http.statusCode),
             !data.isEmpty {
            return url
          }
          return nil
        }
      }
      for await result in group {
        if let live = result {
          group.cancelAll()
          return live
        }
      }
      return nil
    }
    let chosen = winner ?? first
    if let channelID { storeResolvedURL(chosen, for: channelID) }
    return chosen
  }

  /// Warms top channels concurrently in the background right after M3U load so channel zapping is <0.5s.
  static func prewarmChannels(_ channels: [IPTVChannel], limit: Int = 24) {
    let slice = Array(channels.prefix(limit))
    guard !slice.isEmpty else { return }
    Task.detached(priority: .utility) {
      await withTaskGroup(of: Void.self) { group in
        var active = 0
        for ch in slice {
          if cachedPlayableURL(for: ch.id) != nil { continue }
          if active >= 8 {
            await group.next()
            active -= 1
          }
          active += 1
          group.addTask {
            _ = await resolvePlayableURL(channelID: ch.id, candidates: ch.candidateURLs)
          }
        }
      }
    }
  }
}

// MARK: - YouTube Service (yt-dlp + System Proxy)

enum YouTubeService {
  static func discoverYTDLP() -> String? {
    SubprocessRunner.findExecutable(names: ["yt-dlp"])
  }

  static func discoverNode() -> String? {
    SubprocessRunner.findExecutable(names: ["node"])
  }

  static func storedCookieHeader() -> String? {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let session = try? PluginSessionStore().load(pluginID: "mtv.youtube") else { return nil }
    return session.cookieHeader(for: URL(string: "https://www.youtube.com/")!)
  }

  static func isSignedIn() -> Bool {
    storedCookieHeader() != nil
  }

  /// Fetches personalized YouTube Home recommendations or Subscriptions using imported Chrome cookies (~1.5s!).
  static func fetchPersonalFeed(_ feed: YouTubeChannelFeed) async throws -> [YouTubeVideoEntry] {
    guard let cookie = storedCookieHeader() else {
      throw MTVError.message(L("请先在左侧边栏或「设置 → 账号登录」从 Chrome 导入 YouTube 登录"))
    }
    let endpoint = feed == .subscriptions
      ? "https://www.youtube.com/feed/subscriptions"
      : "https://www.youtube.com/"
    guard let url = URL(string: endpoint) else { throw MTVError.message(L("无效的 YouTube 地址")) }
    var req = URLRequest(url: url)
    req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
    req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
    req.setValue(cookie, forHTTPHeaderField: "Cookie")
    let (data, response) = try await SystemProxyResolver.systemSession(timeout: 18).data(for: req)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw MTVError.message(L("YouTube 请求失败（HTTP \(http.statusCode)）"))
    }
    let html = String(decoding: data, as: UTF8.self)
    let entries = YouTubeCatalog.parseWebInitialDataHTML(html, limit: 36)
    guard !entries.isEmpty else {
      throw MTVError.message(L("未能从账号推荐流读取到视频，请尝试重新从 Chrome 导入 YouTube 登录"))
    }
    return entries
  }

  static func search(query: String, limit: Int = 20) async throws -> [YouTubeVideoEntry] {
    guard let ytdlp = discoverYTDLP() else {
      throw MTVError.message(L("未找到 yt-dlp，请先安装至 ~/.local/bin/yt-dlp"))
    }
    let proxy = SystemProxyResolver.httpProxyURLString()
    let node = discoverNode()
    let args = YouTubeCatalog.searchArguments(query: query, limit: limit, proxy: proxy, nodePath: node)
    let res = try await SubprocessRunner.run(executable: ytdlp, arguments: args, timeout: 30)
    guard res.exitCode == 0 else {
      let detail = res.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit \(res.exitCode)"
      throw MTVError.message(L("YouTube 读取失败：\(detail)"))
    }
    return try YouTubeCatalog.parseSearchJSON(res.stdout)
  }

  static func resolveStreamURL(videoID: String) async throws -> URL {
    guard let ytdlp = discoverYTDLP() else {
      throw MTVError.message(L("未找到 yt-dlp"))
    }
    let proxy = SystemProxyResolver.httpProxyURLString()
    let node = discoverNode()
    var tempCookieFile: URL?
    defer {
      if let tempCookieFile { try? FileManager.default.removeItem(at: tempCookieFile) }
    }
    var args: [String] = []
    if let cookie = storedCookieHeader() {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("mtv-yt-\(UUID().uuidString).txt")
      let content = YouTubeCookieFormatter.netscapeText(from: cookie)
      if FileManager.default.createFile(atPath: file.path, contents: Data(content.utf8), attributes: [.posixPermissions: 0o600]) {
        tempCookieFile = file
        args += ["--cookies", file.path]
      }
    }
    if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
    if let node, !node.isEmpty { args += ["--js-runtimes", "node:\(node)"] }
    args += [
      "--no-warnings",
      "-j",
      "--",
      "https://www.youtube.com/watch?v=\(videoID)",
    ]
    let res = try await SubprocessRunner.run(executable: ytdlp, arguments: args, timeout: 30)
    if res.exitCode == 0, let url = try? YouTubeCatalog.parsePlaybackURLJSON(res.stdout) {
      return url
    }
    let detail = res.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? L("未能解析播放地址")
    throw MTVError.message(L("YouTube 解析失败：\(detail)"))
  }
}

// MARK: - NetEase Cloud Music Service

enum NetEaseMusicService {
  private static let nicknameKey = "mtv.netease.nickname"
  private static let userIDKey = "mtv.netease.uid"

  private static let baseHeaders: [String: String] = [
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    "Referer": "https://music.163.com/",
  ]

  static func storedCookieHeader() -> String? {
    guard !CommandLine.arguments.contains("--ui-smoke"),
          let session = try? PluginSessionStore().load(pluginID: "mtv.netease") else { return nil }
    return session.cookieHeader(for: URL(string: "https://music.163.com/")!)
  }

  static func isSignedIn() -> Bool { storedCookieHeader() != nil }
  static func savedNickname() -> String? { UserDefaults.standard.string(forKey: nicknameKey) }
  static func savedUserID() -> String? { UserDefaults.standard.string(forKey: userIDKey) }

  static func clearAccountMeta() {
    UserDefaults.standard.removeObject(forKey: nicknameKey)
    UserDefaults.standard.removeObject(forKey: userIDKey)
  }

  private static func authenticatedRequest(url: URL) -> URLRequest {
    var req = URLRequest(url: url)
    for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
    if let cookie = storedCookieHeader() {
      req.setValue(cookie, forHTTPHeaderField: "Cookie")
    }
    return req
  }

  static func createQRUnikey() async throws -> String {
    guard let url = URL(string: "https://music.163.com/api/login/qrcode/unikey?type=1") else {
      throw MTVError.message(L("无效的网易云二维码接口"))
    }
    let (data, _) = try await SystemProxyResolver.directSession(timeout: 10).data(for: authenticatedRequest(url: url))
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let key = obj["unikey"] as? String, !key.isEmpty else {
      throw MTVError.message(L("无法获取网易云登录二维码"))
    }
    return key
  }

  static func pollQRStatus(key: String) async throws -> (code: Int, message: String, cookie: String?) {
    guard let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
          let url = URL(string: "https://music.163.com/api/login/qrcode/client/login?key=\(encoded)&type=1") else {
      throw MTVError.message(L("无效的二维码校验地址"))
    }
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.httpCookieAcceptPolicy = .always
    config.httpShouldSetCookies = true
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }

    var req = URLRequest(url: url)
    for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
    let (data, response) = try await session.data(for: req)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let code = (obj["code"] as? NSNumber)?.intValue else {
      throw MTVError.message(L("网易云登录状态响应异常"))
    }
    let msg = (obj["message"] as? String) ?? ""
    var cookieHeader: String?
    if code == 803 {
      var pairs: [String: String] = ["os": "pc"]
      if let http = response as? HTTPURLResponse,
         let headers = http.allHeaderFields as? [String: String] {
        for c in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
          if ["MUSIC_U", "__csrf", "NMTID"].contains(c.name), !c.value.isEmpty {
            pairs[c.name] = c.value
          }
        }
      }
      if let stored = config.httpCookieStorage?.cookies(for: url) {
        for c in stored where ["MUSIC_U", "__csrf", "NMTID"].contains(c.name) && !c.value.isEmpty {
          pairs[c.name] = c.value
        }
      }
      if pairs["MUSIC_U"] != nil {
        cookieHeader = pairs.keys.sorted().map { "\($0)=\(pairs[$0]!)" }.joined(separator: "; ")
      }
    }
    return (code, msg, cookieHeader)
  }

  static func fetchAndStoreAccountProfile(cookie: String) async -> String? {
    guard let url = URL(string: "https://music.163.com/api/nuser/account/get") else { return nil }
    var req = URLRequest(url: url)
    for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
    req.setValue(cookie, forHTTPHeaderField: "Cookie")
    guard let (data, _) = try? await SystemProxyResolver.directSession(timeout: 10).data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let profile = obj["profile"] as? [String: Any] else { return nil }
    let nickname = profile["nickname"] as? String
    if let uid = (profile["userId"] as? NSNumber)?.stringValue {
      UserDefaults.standard.set(uid, forKey: userIDKey)
    }
    if let nickname, !nickname.isEmpty {
      UserDefaults.standard.set(nickname, forKey: nicknameKey)
    }
    return nickname
  }

  static func fetchDailyRecommend() async throws -> [NetEaseTrack] {
    guard let url = URL(string: "https://music.163.com/api/v3/discovery/recommend/songs") else {
      throw MTVError.message(L("无效的每日推荐地址"))
    }
    let (data, _) = try await SystemProxyResolver.directSession(timeout: 15).data(for: authenticatedRequest(url: url))
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
    if let payload = obj["data"] as? [String: Any], let daily = payload["dailySongs"] as? [[String: Any]] {
      let wrapped: [String: Any] = ["result": ["tracks": daily]]
      let wrappedData = try JSONSerialization.data(withJSONObject: wrapped)
      return try NetEaseMusicCatalog.parsePlaylistDetailJSON(wrappedData, limit: 60)
    }
    return []
  }

  static func fetchLikedSongs() async throws -> [NetEaseTrack] {
    guard let uid = savedUserID(), !uid.isEmpty,
          let listURL = URL(string: "https://music.163.com/api/user/playlist?uid=\(uid)&limit=2&offset=0") else {
      throw MTVError.message(L("请先扫码登录网易云音乐"))
    }
    let (listData, _) = try await SystemProxyResolver.directSession(timeout: 12).data(for: authenticatedRequest(url: listURL))
    guard let obj = try JSONSerialization.jsonObject(with: listData) as? [String: Any],
          let playlists = obj["playlist"] as? [[String: Any]],
          let firstID = (playlists.first?["id"] as? NSNumber)?.stringValue,
          let detailURL = URL(string: "https://music.163.com/api/playlist/detail?id=\(firstID)") else {
      throw MTVError.message(L("未能读取我喜欢的音乐歌单"))
    }
    let (detailData, _) = try await SystemProxyResolver.directSession(timeout: 15).data(for: authenticatedRequest(url: detailURL))
    return try NetEaseMusicCatalog.parsePlaylistDetailJSON(detailData, limit: 80)
  }

  static func fetchChart(_ chart: NetEaseChart) async throws -> [NetEaseTrack] {
    guard let url = URL(string: "https://music.163.com/api/playlist/detail?id=\(chart.rawValue)") else {
      throw MTVError.message(L("无效的榜单地址"))
    }
    let (data, _) = try await SystemProxyResolver.directSession(timeout: 15).data(for: authenticatedRequest(url: url))
    return try NetEaseMusicCatalog.parsePlaylistDetailJSON(data, limit: 80)
  }

  static func search(query: String, limit: Int = 30) async throws -> [NetEaseTrack] {
    guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
          let url = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&limit=\(limit)") else {
      throw MTVError.message(L("无效的搜索词"))
    }
    let (data, _) = try await SystemProxyResolver.directSession(timeout: 15).data(for: authenticatedRequest(url: url))
    return try NetEaseMusicCatalog.parseSearchJSON(data)
  }

  static func resolveAudioURL(trackID: String) async throws -> URL {
    guard NetEaseMusicCatalog.isValidTrackID(trackID),
          let url = URL(string: "https://music.163.com/api/song/enhance/player/url?ids=[\(trackID)]&br=320000") else {
      throw MTVError.message(L("无效的歌曲编号"))
    }
    let (data, _) = try await SystemProxyResolver.directSession(timeout: 12).data(for: authenticatedRequest(url: url))
    if let stream = try NetEaseMusicCatalog.parseSongURLJSON(data) {
      return stream
    }
    throw MTVError.message(isSignedIn()
      ? L("该曲目需要网易云黑胶 VIP 版权授权，暂无法直接播放")
      : L("该曲目需要登录网易云账号或黑胶 VIP，请在左侧边栏扫码登录"))
  }

  static func fetchLyrics(trackID: String) async -> [LyricLine] {
    guard NetEaseMusicCatalog.isValidTrackID(trackID),
          let url = URL(string: "https://music.163.com/api/song/lyric?id=\(trackID)&lv=1") else { return [] }
    var req = URLRequest(url: url)
    for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
    guard let (data, _) = try? await SystemProxyResolver.directSession(timeout: 8).data(for: req) else { return [] }
    return NetEaseMusicCatalog.parseLyricsJSON(data)
  }
}
