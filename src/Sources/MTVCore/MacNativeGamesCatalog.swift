import Foundation

public struct MacNativeGame: Identifiable, Hashable, Codable, Sendable {
  public let id: String
  public let title: String
  public let bundleID: String
  public let gameKey: String?
  public let appPath: String
  public let version: String
  public let coverPath: String?

  public init(
    id: String, title: String, bundleID: String, gameKey: String? = nil,
    appPath: String, version: String = "", coverPath: String? = nil
  ) {
    self.id = id
    self.title = title
    self.bundleID = bundleID
    self.gameKey = gameKey
    self.appPath = appPath
    self.version = version
    self.coverPath = coverPath
  }

  public func toMediaItem() -> MediaItem {
    let subtitle = version.isEmpty ? "MacNativeGames" : "MacNativeGames · v\(version)"
    let posterURL = coverPath.map { URL(fileURLWithPath: $0).absoluteString }
    return MediaItem(
      id: id,
      title: title,
      subtitle: subtitle,
      overview: appPath,
      poster: posterURL,
      url: nil,
      source: "mtv.macnativegames",
      reference: appPath,
      kind: .video
    )
  }
}

public enum MacNativeGamesCatalog {
  public static let launcherBundleID = "org.macnativegames.launcher"
  public static let customFoldersDefaultsKey = "mtv.macnativegames.folders"

  /// Known MacNativeGames GameTDB cover IDs (mirrors MNG Launcher's GameCatalog.gameTDB)
  /// so MacTV automatically reuses covers already downloaded by MNG Launcher.
  public static let knownGameTDB: [String: String] = [
    "totk": "AXN7A", "botw": "AAAAA", "odyssey": "AAACA", "mk8dx": "AABPA",
    "ssbu": "AAABA", "acnh": "ACBAA", "wonder": "AQMXA", "dread": "AYL8A",
    "eow": "BDGEA", "lm3": "AG3JA", "kirby": "ARZGA", "pla": "AW7KA",
    "pokesv": "ALZXA", "xc3": "AZ3HA", "xcx": "BAS6A", "p5r": "A25LA",
    "by3": "AXB7A", "w3": "AURVA", "ori": "AV2BA", "unicorn": "BB44A",
    "jamboree": "A7HLA", "mvdk": "A97PA", "dave": "BC3BA", "tmnt": "A4LWA",
    "mv": "A97PA", "ark": "A8B3A"
  ]

  /// Friendly localized titles for well-known MacNativeGames bundle suffixes when a bundle
  /// only carries an English CFBundleName.
  private static let knownLocalizedTitles: [String: String] = [
    "totk": "塞尔达传说：王国之泪",
    "totk2": "塞尔达传说：王国之泪 NS2",
    "botw": "塞尔达传说：旷野之息",
    "botw2": "塞尔达传说：旷野之息 NS2",
    "bananza": "咚奇刚：蕉力全开",
    "pokopia": "宝可梦 Pokopia",
    "splatoonraiders": "斯普拉遁：Raiders",
    "oot": "塞尔达传说：时之笛",
    "odyssey": "超级马力欧：奥德赛",
    "wonder": "超级马力欧兄弟：惊奇",
    "acnh": "集合啦！动物森友会",
    "ra2": "红色警戒 2"
  ]

  public static func defaultSearchDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
    [
      URL(fileURLWithPath: "/Applications", isDirectory: true),
      home.appendingPathComponent("Applications", isDirectory: true),
      home.appendingPathComponent("Applications/MacNativeGames", isDirectory: true),
      home.appendingPathComponent("Games", isDirectory: true)
    ]
  }

  public static func defaultInstalledReportURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/MacNativeGames/installed.json")
  }

  public static func defaultCoverCacheDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Caches/org.macnativegames.launcher/covers", isDirectory: true)
  }

  public static func loadCustomFolders(defaults: UserDefaults = .standard) -> [String] {
    (defaults.stringArray(forKey: customFoldersDefaultsKey) ?? [])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  public static func addCustomFolder(_ path: String, defaults: UserDefaults = .standard) {
    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
    var folders = loadCustomFolders(defaults: defaults)
    if !folders.contains(standardized) {
      folders.append(standardized)
      defaults.set(folders, forKey: customFoldersDefaultsKey)
    }
  }

  public static func removeCustomFolder(_ path: String, defaults: UserDefaults = .standard) {
    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
    var folders = loadCustomFolders(defaults: defaults)
    folders.removeAll { $0 == standardized || $0 == path }
    defaults.set(folders, forKey: customFoldersDefaultsKey)
  }

  public static func discover(
    searchDirectories: [URL]? = nil,
    customFolders: [String] = [],
    installedReportURL: URL? = nil,
    coverCacheDirectory: URL? = nil,
    prefersChinese: Bool = true
  ) -> [MacNativeGame] {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let coverDir = coverCacheDirectory ?? defaultCoverCacheDirectory(home: home)
    let reportURL = installedReportURL ?? defaultInstalledReportURL(home: home)

    var seenPaths = Set<String>()
    var results: [MacNativeGame] = []

    func register(appURL: URL, hintedGameKey: String? = nil) {
      let canonical = appURL.resolvingSymlinksInPath().standardizedFileURL
      guard canonical.pathExtension.lowercased() == "app" else { return }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: canonical.path, isDirectory: &isDir), isDir.boolValue else { return }
      guard seenPaths.insert(canonical.path).inserted else { return }
      if let game = inspectBundle(
        at: canonical,
        hintedGameKey: hintedGameKey,
        coverCacheDirectory: coverDir,
        prefersChinese: prefersChinese
      ) {
        results.append(game)
      }
    }

    // 1. Read MNG Launcher's persisted installed.json when present.
    for entry in readInstalledReport(at: reportURL) {
      register(appURL: URL(fileURLWithPath: entry.appPath), hintedGameKey: entry.gameKey)
    }

    // 2. Scan default + custom directories (plus <dir>/app since MNG Launcher writes apps into <location>/app).
    var scanDirs = searchDirectories ?? defaultSearchDirectories(home: home)
    for folder in customFolders {
      let base = URL(fileURLWithPath: folder, isDirectory: true)
      scanDirs.append(base)
      scanDirs.append(base.appendingPathComponent("app", isDirectory: true))
    }

    var visitedDirs = Set<String>()
    for dir in scanDirs {
      let canonicalDir = dir.resolvingSymlinksInPath().standardizedFileURL
      guard visitedDirs.insert(canonicalDir.path).inserted else { continue }
      guard let children = try? fm.contentsOfDirectory(
        at: canonicalDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
      ) else { continue }
      for child in children where child.pathExtension.lowercased() == "app" {
        register(appURL: child)
      }
    }

    return results.sorted {
      let cmp = $0.title.localizedStandardCompare($1.title)
      return cmp == .orderedSame ? $0.appPath < $1.appPath : cmp == .orderedAscending
    }
  }

  public static func discoverLauncherApp(
    searchDirectories: [URL]? = nil,
    customFolders: [String] = []
  ) -> URL? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    var dirs = searchDirectories ?? defaultSearchDirectories(home: home)
    dirs.append(contentsOf: customFolders.map { URL(fileURLWithPath: $0, isDirectory: true) })
    for dir in dirs {
      let candidate = dir.appendingPathComponent("MNG Launcher.app")
      if let plist = readInfoPlist(at: candidate),
        (plist["CFBundleIdentifier"] as? String) == launcherBundleID
      {
        return candidate.resolvingSymlinksInPath().standardizedFileURL
      }
    }
    return nil
  }

  public static func inspectBundle(
    at appURL: URL,
    hintedGameKey: String? = nil,
    coverCacheDirectory: URL? = nil,
    prefersChinese: Bool = true
  ) -> MacNativeGame? {
    guard let plist = readInfoPlist(at: appURL) else { return nil }
    let bundleID = (plist["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let hasMNGDataFolder = (plist["MNGGameDataFolder"] as? String)?.isEmpty == false

    // Exclude MNG Launcher itself and nested data/shader sub-bundles.
    if bundleID == launcherBundleID { return nil }
    if bundleID.contains(".data.") || bundleID.contains(".shaders.") { return nil }

    let isMNG = bundleID.hasPrefix("org.macnativegames.") || hasMNGDataFolder
    guard isMNG else { return nil }

    let suffix = bundleID.hasPrefix("org.macnativegames.")
      ? String(bundleID.dropFirst("org.macnativegames.".count)).lowercased()
      : nil
    let gameKey = hintedGameKey?.lowercased() ?? suffix

    let rawName = (plist["CFBundleDisplayName"] as? String)
      ?? (plist["CFBundleName"] as? String)
      ?? appURL.deletingPathExtension().lastPathComponent
    let title: String
    if prefersChinese, let key = gameKey, let localized = knownLocalizedTitles[key] {
      title = localized
    } else {
      title = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let version = (plist["CFBundleShortVersionString"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)

    let coverPath = resolveCoverPath(
      appURL: appURL,
      plist: plist,
      gameKey: gameKey,
      coverCacheDirectory: coverCacheDirectory
    )

    return MacNativeGame(
      id: bundleID.isEmpty ? appURL.path : bundleID,
      title: title.isEmpty ? appURL.deletingPathExtension().lastPathComponent : title,
      bundleID: bundleID,
      gameKey: gameKey,
      appPath: appURL.path,
      version: version,
      coverPath: coverPath
    )
  }

  private struct InstalledHint {
    let appPath: String
    let gameKey: String?
  }

  private static func readInstalledReport(at url: URL) -> [InstalledHint] {
    guard let data = try? Data(contentsOf: url), data.count <= 2_000_000,
      let raw = try? JSONSerialization.jsonObject(with: data)
    else { return [] }
    let items: [[String: Any]]
    if let dict = raw as? [String: Any], let apps = dict["apps"] as? [[String: Any]] {
      items = apps
    } else if let array = raw as? [[String: Any]] {
      items = array
    } else {
      return []
    }
    return items.compactMap { entry in
      guard let path = entry["app"] as? String, !path.isEmpty else { return nil }
      return InstalledHint(appPath: path, gameKey: entry["game"] as? String)
    }
  }

  private static func readInfoPlist(at appURL: URL) -> [String: Any]? {
    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
      let object = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    return object
  }

  private static func resolveCoverPath(
    appURL: URL,
    plist: [String: Any],
    gameKey: String?,
    coverCacheDirectory: URL?
  ) -> String? {
    let fm = FileManager.default
    // 1. Prefer GameTDB box cover cached by MNG Launcher when available.
    if let coverDir = coverCacheDirectory, let key = gameKey {
      var prefixes = [key]
      if let tdb = knownGameTDB[key] { prefixes.insert(tdb, at: 0) }
      for prefix in prefixes {
        for ext in ["jpg", "jpeg", "png", "webp"] {
          let candidate = coverDir.appendingPathComponent("\(prefix).\(ext)")
          if fm.fileExists(atPath: candidate.path) { return candidate.path }
        }
      }
    }
    // 2. Fall back to the built .app's own icon file (supports custom CFBundleIconFile like OdysseyIcon).
    let resources = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
    let declared = (plist["CFBundleIconFile"] as? String ?? "AppIcon").trimmingCharacters(in: .whitespacesAndNewlines)
    var candidates: [String] = []
    if !declared.isEmpty {
      candidates.append(declared)
      if !declared.lowercased().hasSuffix(".icns") { candidates.append(declared + ".icns") }
    }
    candidates.append("AppIcon.icns")
    for name in candidates {
      let file = resources.appendingPathComponent(name)
      if fm.fileExists(atPath: file.path) { return file.path }
    }
    return nil
  }
}
