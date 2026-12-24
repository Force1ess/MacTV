import Foundation
import Testing
@testable import MTVCore

struct MacNativeGamesCatalogTests {
  private func makeAppBundle(
    at url: URL,
    bundleID: String,
    name: String,
    version: String = "1.4.3",
    iconFile: String? = "AppIcon",
    extraPlist: [String: Any] = [:]
  ) throws {
    let fm = FileManager.default
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    let resources = contents.appendingPathComponent("Resources", isDirectory: true)
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    var plist: [String: Any] = [
      "CFBundleIdentifier": bundleID,
      "CFBundleName": name,
      "CFBundleDisplayName": name,
      "CFBundleShortVersionString": version,
      "CFBundlePackageType": "APPL"
    ]
    if let iconFile {
      plist["CFBundleIconFile"] = iconFile
      let filename = iconFile.hasSuffix(".icns") ? iconFile : iconFile + ".icns"
      try Data([0x69, 0x63, 0x6E, 0x73]).write(to: resources.appendingPathComponent(filename))
    }
    for (k, v) in extraPlist { plist[k] = v }
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
  }

  @Test func discoversMacNativeGamesFromReportDefaultAndCustomSubfolders() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("mactv-mng-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
    let customRoot = root.appendingPathComponent("CustomLocation", isDirectory: true)
    let customAppSubdir = customRoot.appendingPathComponent("app", isDirectory: true)
    let coverCache = root.appendingPathComponent("covers", isDirectory: true)
    try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: customAppSubdir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: coverCache, withIntermediateDirectories: true)

    // 1. Standard MNG game in /Applications with cached GameTDB cover
    let totkApp = appsDir.appendingPathComponent("Tears of the Kingdom.app")
    try makeAppBundle(at: totkApp, bundleID: "org.macnativegames.totk", name: "Tears of the Kingdom", version: "1.4.3")
    let totkCover = coverCache.appendingPathComponent("AXN7A.jpg")
    try Data([0xFF, 0xD8, 0xFF]).write(to: totkCover)

    // 2. Game built inside <custom>/app with custom CFBundleIconFile (no GameTDB cover -> uses .icns)
    let odysseyApp = customAppSubdir.appendingPathComponent("Super Mario Odyssey.app")
    try makeAppBundle(
      at: odysseyApp, bundleID: "org.macnativegames.odyssey",
      name: "Super Mario Odyssey", version: "1.3.0", iconFile: "OdysseyIcon")

    // 3. Game with MNGGameDataFolder in installed.json outside search dirs
    let externalDir = root.appendingPathComponent("ExternalDrive", isDirectory: true)
    try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
    let botwApp = externalDir.appendingPathComponent("Breath of the Wild.app")
    try makeAppBundle(
      at: botwApp, bundleID: "org.custom.botw", name: "Breath of the Wild",
      version: "1.6.0", extraPlist: ["MNGGameDataFolder": "/tmp/gamedata"])

    // 4. Non-game bundles that MUST be excluded: MNG Launcher, .data., .shaders., unrelated app
    try makeAppBundle(at: appsDir.appendingPathComponent("MNG Launcher.app"), bundleID: "org.macnativegames.launcher", name: "MNG Launcher")
    try makeAppBundle(at: appsDir.appendingPathComponent("TOTKData.app"), bundleID: "org.macnativegames.totk.data.143", name: "Game data")
    try makeAppBundle(at: appsDir.appendingPathComponent("TOTKShaders.app"), bundleID: "org.macnativegames.totk.shaders.143", name: "Shaders")
    try makeAppBundle(at: appsDir.appendingPathComponent("Safari.app"), bundleID: "com.apple.Safari", name: "Safari")

    let reportURL = root.appendingPathComponent("installed.json")
    let report = ["apps": [
      ["game": "botw", "app": botwApp.path],
      ["game": "totk", "app": totkApp.path], // duplicate of appsDir -> must deduplicate
      ["game": "missing", "app": root.appendingPathComponent("Deleted.app").path]
    ]]
    try JSONSerialization.data(withJSONObject: report).write(to: reportURL)

    let discovered = MacNativeGamesCatalog.discover(
      searchDirectories: [appsDir],
      customFolders: [customRoot.path],
      installedReportURL: reportURL,
      coverCacheDirectory: coverCache,
      prefersChinese: true
    )

    #expect(discovered.count == 3)
    let totk = try #require(discovered.first { $0.bundleID == "org.macnativegames.totk" })
    #expect(totk.title == "塞尔达传说：王国之泪")
    #expect(totk.coverPath == totkCover.path)
    #expect(totk.toMediaItem().source == "mtv.macnativegames")

    let odyssey = try #require(discovered.first { $0.bundleID == "org.macnativegames.odyssey" })
    #expect(odyssey.title == "超级马力欧：奥德赛")
    #expect(odyssey.coverPath?.hasSuffix("OdysseyIcon.icns") == true)

    let botw = try #require(discovered.first { $0.bundleID == "org.custom.botw" })
    #expect(botw.title == "塞尔达传说：旷野之息")

    // Launcher discovery locates MNG Launcher.app cleanly
    let launcher = MacNativeGamesCatalog.discoverLauncherApp(searchDirectories: [appsDir])
    #expect(launcher?.lastPathComponent == "MNG Launcher.app")
  }

  @Test func customFoldersPersistAndRemoveCleanly() throws {
    let suiteName = "mtv.mng.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    MacNativeGamesCatalog.addCustomFolder("/tmp/MNGGames", defaults: defaults)
    MacNativeGamesCatalog.addCustomFolder("/tmp/MNGGames/", defaults: defaults) // deduplicated
    #expect(MacNativeGamesCatalog.loadCustomFolders(defaults: defaults) == ["/tmp/MNGGames"])
    MacNativeGamesCatalog.removeCustomFolder("/tmp/MNGGames", defaults: defaults)
    #expect(MacNativeGamesCatalog.loadCustomFolders(defaults: defaults).isEmpty)
  }

  @Test func nativeLibraryMacNativeGamesManifestValidatesAndNormalizes() throws {
    let manifestJSON = Data(#"""
    {
      "id": "community.macnativegames",
      "name": "MacNativeGames",
      "localizedNames": {"en": "Native Games", "zh-Hans": "原生游戏"},
      "version": "0.1.0",
      "apiVersion": 2,
      "entry": "plugin.js",
      "domains": [],
      "capabilities": ["browse", "search", "library"],
      "nativeLibraries": ["macnativegames"],
      "presentation": {"symbol": "gamecontroller.fill", "tint": "blue", "showOnHome": true}
    }
    """#.utf8)
    let manifest = try JSONDecoder().decode(PluginManifest.self, from: manifestJSON)
    try manifest.validate()

    // NativeLibrary responds cleanly to declared macnativegames service without leaking local paths
    let data = try NativeLibrary.shared.request(
      pluginID: manifest.id,
      services: manifest.nativeLibraries ?? [],
      service: "macnativegames",
      input: ["query": ""]
    )
    let page = try JSONDecoder().decode(PluginPage.self, from: data)
    let normalized = try PluginContentValidator.normalize(page.items, manifest: manifest)
    for item in normalized {
      #expect(item.url == nil)
      #expect(item.poster == nil)
      #expect(item.source == manifest.id)
    }

    // Undeclared plugin cannot access macnativegames native library
    #expect(throws: (any Error).self) {
      _ = try NativeLibrary.shared.request(
        pluginID: "untrusted.plugin",
        services: ["music"],
        service: "macnativegames",
        input: [:]
      )
    }
  }
}
