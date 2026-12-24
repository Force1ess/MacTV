import Foundation
import Testing
@testable import MTVCore

struct RetroArchAndAppsTests {
  @Test func parsesJSONPlaylistsBoxartsCoresAndLaunchArgs() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("mactv-ra-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let fm = FileManager.default
    let coresDir = root.appendingPathComponent("cores", isDirectory: true)
    let playlistsDir = root.appendingPathComponent("playlists", isDirectory: true)
    let thumbsDir = root.appendingPathComponent("thumbnails/Sony - PlayStation Portable/Named_Boxarts", isDirectory: true)
    let romDir = root.appendingPathComponent("ROMs", isDirectory: true)
    try fm.createDirectory(at: coresDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: playlistsDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: romDir, withIntermediateDirectories: true)

    let ppssppCore = coresDir.appendingPathComponent("ppsspp_libretro.dylib")
    let mgbaCore = coresDir.appendingPathComponent("mgba_libretro.dylib")
    try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: ppssppCore)
    try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: mgbaCore)

    let gowROM = romDir.appendingPathComponent("GodOfWar.iso")
    let gbaROM = romDir.appendingPathComponent("Pokemon Emerald.gba")
    try Data("iso".utf8).write(to: gowROM)
    try Data("gba".utf8).write(to: gbaROM)

    let gowThumb = thumbsDir.appendingPathComponent("God of War_ Chains _ Olympus.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: gowThumb)

    let lplJSON: [String: Any] = [
      "version": "1.5",
      "default_core_path": ppssppCore.path,
      "default_core_name": "PPSSPP",
      "items": [
        [
          "path": gowROM.path,
          "label": "God of War: Chains & Olympus",
          "core_path": "DETECT",
          "core_name": "DETECT",
          "db_name": "Sony - PlayStation Portable.lpl"
        ]
      ]
    ]
    try JSONSerialization.data(withJSONObject: lplJSON)
      .write(to: playlistsDir.appendingPathComponent("Sony - PlayStation Portable.lpl"))

    let snapshot = RetroArchCatalog.discover(
      appURL: URL(fileURLWithPath: "/Applications/RetroArch.app"),
      dataDirectory: root,
      customROMFolders: [romDir.path]
    )

    #expect(snapshot.cores.count == 2)
    #expect(snapshot.cores.contains { $0.id == "ppsspp" && $0.system == "PSP" })
    #expect(snapshot.cores.contains { $0.id == "mgba" && $0.system == "GBA" })
    #expect(snapshot.games.count == 2)
    #expect(snapshot.systems == ["GBA", "PSP"])

    let pspGame = try #require(snapshot.games.first { $0.system == "PSP" })
    #expect(pspGame.title == "God of War: Chains & Olympus")
    #expect(pspGame.artworkPath == gowThumb.path)
    #expect(RetroArchCatalog.launchArguments(for: pspGame, cores: snapshot.cores, fullscreen: true) == ["-f", "-L", ppssppCore.path, gowROM.path])

    let gbaGame = try #require(snapshot.games.first { $0.system == "GBA" })
    let resolvedMGBA = try #require(gbaGame.corePath)
    #expect(URL(fileURLWithPath: resolvedMGBA).resolvingSymlinksInPath().path == mgbaCore.resolvingSymlinksInPath().path)
    #expect(RetroArchCatalog.launchArguments(for: gbaGame, cores: snapshot.cores, fullscreen: true) == ["-f", "-L", resolvedMGBA, gbaROM.path])
  }

  @Test func discoversInstalledAppsExcludingMacTVAndBackgroundAgents() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("mactv-apps-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let userApps = root.appendingPathComponent("Applications", isDirectory: true)
    let sysApps = root.appendingPathComponent("SystemApplications", isDirectory: true)
    try FileManager.default.createDirectory(at: userApps, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sysApps, withIntermediateDirectories: true)

    func writeApp(_ dir: URL, name: String, bundleID: String, extra: [String: Any] = [:]) throws {
      let contents = dir.appendingPathComponent("\(name).app/Contents", isDirectory: true)
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      var plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundleDisplayName": name]
      for (k, v) in extra { plist[k] = v }
      let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    try writeApp(userApps, name: "RetroArch", bundleID: "com.libretro.RetroArch", extra: ["LSApplicationCategoryType": "public.app-category.games"])
    try writeApp(userApps, name: "MacTV", bundleID: "local.mtv.preview")
    try writeApp(userApps, name: "HiddenHelper", bundleID: "com.example.helper", extra: ["LSUIElement": true])
    try writeApp(sysApps, name: "Music", bundleID: "com.apple.Music", extra: ["LSApplicationCategoryType": "public.app-category.music"])

    let apps = InstalledAppsCatalog.discover(
      directories: [(userApps, false), (sysApps, true)],
      includeSystemApps: true
    )
    #expect(apps.map(\.bundleID) == ["com.libretro.RetroArch", "com.apple.Music"])
    #expect(apps[0].category == "游戏")
    #expect(apps[0].isSystemApp == false)
    #expect(apps[1].isSystemApp == true)
  }

  @Test func recognizesDOSArcadeAndJavaGamesByFolderAndExtension() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("mactv-ra-2d-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let fm = FileManager.default
    let coresDir = root.appendingPathComponent("cores", isDirectory: true)
    let romRoot = root.appendingPathComponent("ROMs", isDirectory: true)
    let dosDir = romRoot.appendingPathComponent("DOS", isDirectory: true)
    let arcadeDir = romRoot.appendingPathComponent("Arcade", isDirectory: true)
    let j2meDir = romRoot.appendingPathComponent("J2ME", isDirectory: true)
    for d in [coresDir, dosDir, arcadeDir, j2meDir] {
      try fm.createDirectory(at: d, withIntermediateDirectories: true)
    }

    let dosCore = coresDir.appendingPathComponent("dosbox_pure_libretro.dylib")
    let fbneoCore = coresDir.appendingPathComponent("fbneo_libretro.dylib")
    let j2meCore = coresDir.appendingPathComponent("freej2me_plus_libretro.dylib")
    for c in [dosCore, fbneoCore, j2meCore] {
      try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: c)
    }

    let dosZip = dosDir.appendingPathComponent("JYQXZ.zip")
    let arcadeZip = arcadeDir.appendingPathComponent("wof.zip")
    let javaJar = j2meDir.appendingPathComponent("ManJiangHong.jar")
    for r in [dosZip, arcadeZip, javaJar] {
      try Data("rom".utf8).write(to: r)
    }

    let snapshot = RetroArchCatalog.discover(
      appURL: URL(fileURLWithPath: "/Applications/RetroArch.app"),
      dataDirectory: root,
      customROMFolders: [romRoot.path]
    )

    let dosGame = try #require(snapshot.games.first { $0.title == "JYQXZ" })
    #expect(dosGame.system == "DOS")
    #expect(dosGame.coreName == "DOSBox Pure")

    let arcadeGame = try #require(snapshot.games.first { $0.title == "wof" })
    #expect(arcadeGame.system == "街机")
    #expect(arcadeGame.coreName == "FBNeo")

    let javaGame = try #require(snapshot.games.first { $0.title == "ManJiangHong" })
    #expect(javaGame.system == "Java")
    #expect(javaGame.coreName == "FreeJ2ME-Plus")
  }
}
