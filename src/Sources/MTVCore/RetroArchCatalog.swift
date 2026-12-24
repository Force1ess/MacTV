import Foundation

public struct RetroArchCore: Identifiable, Hashable, Codable, Sendable {
  public let id: String
  public let name: String
  public let system: String
  public let path: String

  public init(id: String, name: String, system: String, path: String) {
    self.id = id
    self.name = name
    self.system = system
    self.path = path
  }
}

public struct RetroArchGame: Identifiable, Hashable, Codable, Sendable {
  public let id: String
  public let title: String
  public let romPath: String
  public let system: String
  public let playlistName: String
  public let corePath: String?
  public let coreName: String
  public let artworkPath: String?

  public init(
    id: String, title: String, romPath: String, system: String, playlistName: String,
    corePath: String? = nil, coreName: String = "", artworkPath: String? = nil
  ) {
    self.id = id
    self.title = title
    self.romPath = romPath
    self.system = system
    self.playlistName = playlistName
    self.corePath = corePath
    self.coreName = coreName
    self.artworkPath = artworkPath
  }

  public func toMediaItem() -> MediaItem {
    let subtitle = coreName.isEmpty ? system : "\(system) · \(coreName)"
    let posterURL = artworkPath.map { URL(fileURLWithPath: $0).absoluteString }
    return MediaItem(
      id: id,
      title: title,
      subtitle: subtitle,
      overview: romPath,
      poster: posterURL,
      url: nil,
      source: "mtv.retroarch",
      reference: id,
      kind: .video
    )
  }
}

public struct RetroArchLibrarySnapshot: Sendable {
  public let appURL: URL?
  public let cores: [RetroArchCore]
  public let games: [RetroArchGame]
  public let systems: [String]

  public init(appURL: URL?, cores: [RetroArchCore], games: [RetroArchGame]) {
    self.appURL = appURL
    self.cores = cores
    self.games = games
    var seen = Set<String>()
    var ordered: [String] = []
    for game in games where seen.insert(game.system).inserted {
      ordered.append(game.system)
    }
    self.systems = ordered.sorted()
  }
}

public enum RetroArchCatalog {
  public static let bundleID = "com.libretro.RetroArch"
  public static let customROMFoldersDefaultsKey = "mtv.retroarch.romFolders"

  private static let knownCores: [(prefix: String, name: String, system: String, extensions: Set<String>)] = [
    ("ppsspp", "PPSSPP", "PSP", ["iso", "cso", "pbp", "elf"]),
    ("swanstation", "SwanStation", "PS1", ["chd", "cue", "pbp", "m3u"]),
    ("beetle_psx", "Beetle PSX", "PS1", ["chd", "cue", "pbp", "m3u"]),
    ("pcsx_rearmed", "PCSX ReARMed", "PS1", ["chd", "cue", "pbp", "m3u"]),
    ("mgba", "mGBA", "GBA", ["gba"]),
    ("vbam", "VBA-M", "GBA", ["gba"]),
    ("gambatte", "Gambatte", "GB/GBC", ["gb", "gbc"]),
    ("sameboy", "SameBoy", "GB/GBC", ["gb", "gbc"]),
    ("melonds", "melonDS", "NDS", ["nds"]),
    ("desmume", "DeSmuME", "NDS", ["nds"]),
    ("citra", "Citra", "3DS", ["3ds", "cci", "cxi"]),
    ("azahar", "Azahar", "3DS", ["3ds", "cci", "cxi"]),
    ("snes9x", "Snes9x", "SNES", ["sfc", "smc"]),
    ("bsnes", "bsnes", "SNES", ["sfc", "smc"]),
    ("mesen", "Mesen", "NES", ["nes", "fds"]),
    ("fceumm", "FCEUmm", "NES", ["nes", "fds"]),
    ("nestopia", "Nestopia", "NES", ["nes", "fds"]),
    ("mupen64plus", "Mupen64Plus", "N64", ["n64", "z64", "v64"]),
    ("parallel_n64", "ParaLLEl N64", "N64", ["n64", "z64", "v64"]),
    ("dolphin", "Dolphin", "GameCube / Wii", ["rvz", "gcm", "wbfs", "gcz"]),
    ("flycast", "Flycast", "Dreamcast", ["cdi", "gdi"]),
    ("genesis_plus_gx", "Genesis Plus GX", "MD / Genesis", ["md", "gen", "smd", "gg", "sms"]),
    ("fbneo", "FBNeo", "街机", ["zip"]),
    ("mame", "MAME", "街机", ["zip"]),
    ("dosbox_pure", "DOSBox Pure", "DOS", ["dosz", "zip", "exe", "com", "bat"]),
    ("dosbox", "DOSBox", "DOS", ["dosz", "zip", "exe", "com", "bat"]),
    ("freej2me", "FreeJ2ME-Plus", "Java", ["jar", "jad"])
  ]

  private static let extensionToSystem: [String: String] = [
    "iso": "PSP", "cso": "PSP", "pbp": "PSP",
    "gba": "GBA", "gb": "GB/GBC", "gbc": "GB/GBC",
    "nds": "NDS", "3ds": "3DS", "cci": "3DS",
    "sfc": "SNES", "smc": "SNES", "nes": "NES", "fds": "NES",
    "n64": "N64", "z64": "N64", "v64": "N64",
    "chd": "PS1", "cue": "PS1", "m3u": "PS1",
    "rvz": "GameCube / Wii", "wbfs": "GameCube / Wii", "gcm": "GameCube / Wii",
    "md": "MD / Genesis", "gen": "MD / Genesis", "gdi": "Dreamcast",
    "dosz": "DOS", "jar": "Java"
  ]

  public static func defaultDataDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Application Support/RetroArch", isDirectory: true)
  }

  public static func loadCustomROMFolders(defaults: UserDefaults = .standard) -> [String] {
    (defaults.stringArray(forKey: customROMFoldersDefaultsKey) ?? [])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  public static func addCustomROMFolder(_ path: String, defaults: UserDefaults = .standard) {
    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
    var folders = loadCustomROMFolders(defaults: defaults)
    if !folders.contains(standardized) {
      folders.append(standardized)
      defaults.set(folders, forKey: customROMFoldersDefaultsKey)
    }
  }

  public static func discoverApp(
    searchDirectories: [URL]? = nil
  ) -> URL? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let dirs = searchDirectories ?? [
      URL(fileURLWithPath: "/Applications", isDirectory: true),
      home.appendingPathComponent("Applications", isDirectory: true)
    ]
    for dir in dirs {
      for name in ["RetroArch.app", "RetroArch Metal.app"] {
        let candidate = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: candidate.path) {
          return candidate.resolvingSymlinksInPath().standardizedFileURL
        }
      }
    }
    return nil
  }

  public static func discover(
    appURL: URL? = nil,
    dataDirectory: URL? = nil,
    customROMFolders: [String] = []
  ) -> RetroArchLibrarySnapshot {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let dataDir = dataDirectory ?? defaultDataDirectory(home: home)
    let resolvedApp = appURL ?? discoverApp()
    let config = parseConfig(at: dataDir.appendingPathComponent("config/retroarch.cfg"), dataDir: dataDir, home: home)

    let coresDir = config["libretro_directory"].map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? dataDir.appendingPathComponent("cores", isDirectory: true)
    let playlistsDir = config["playlist_directory"].map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? dataDir.appendingPathComponent("playlists", isDirectory: true)
    let thumbnailsDir = config["thumbnails_directory"].map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? dataDir.appendingPathComponent("thumbnails", isDirectory: true)

    var coreSearchDirs = [coresDir]
    if let resolvedApp {
      coreSearchDirs.append(resolvedApp.appendingPathComponent("Contents/Resources/cores", isDirectory: true))
    }
    let cores = discoverCores(in: coreSearchDirs)

    var games: [RetroArchGame] = []
    var seenROMs = Set<String>()

    // 1. Parse all RetroArch .lpl playlists
    if let lplFiles = try? fm.contentsOfDirectory(at: playlistsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
      for file in lplFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
      where file.pathExtension.lowercased() == "lpl" {
        let playlistName = file.deletingPathExtension().lastPathComponent
        let parsed = parsePlaylist(at: file, playlistName: playlistName, thumbnailsDir: thumbnailsDir, cores: cores)
        for game in parsed {
          let key = URL(fileURLWithPath: game.romPath).standardizedFileURL.path
          if seenROMs.insert(key).inserted { games.append(game) }
        }
      }
    }

    // 2. Scan optional user-added ROM folders (recursive up to depth 3)
    for folder in customROMFolders {
      let root = URL(fileURLWithPath: folder, isDirectory: true)
      for rom in scanROMFiles(in: root, maxDepth: 3) {
        let key = rom.standardizedFileURL.path
        guard seenROMs.insert(key).inserted else { continue }
        let ext = rom.pathExtension.lowercased()
        guard let system = inferSystem(for: rom, root: root) else { continue }
        let matchedCore = matchCore(forExtension: ext, system: system, cores: cores)
        let title = rom.deletingPathExtension().lastPathComponent
        let artwork = resolveSidecarOrThumbnail(rom: rom, title: title, system: system, thumbnailsDir: thumbnailsDir)
        games.append(RetroArchGame(
          id: "rom:" + key,
          title: title,
          romPath: key,
          system: system,
          playlistName: system,
          corePath: matchedCore?.path,
          coreName: matchedCore?.name ?? "",
          artworkPath: artwork
        ))
      }
    }

    let sorted = games.sorted { lhs, rhs in
      if lhs.system != rhs.system { return lhs.system < rhs.system }
      return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
    return RetroArchLibrarySnapshot(appURL: resolvedApp, cores: cores, games: sorted)
  }

  public static func discoverCores(in directories: [URL]) -> [RetroArchCore] {
    let fm = FileManager.default
    var seen = Set<String>()
    var results: [RetroArchCore] = []
    for dir in directories {
      guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
      for file in files where file.pathExtension.lowercased() == "dylib" {
        let filename = file.deletingPathExtension().lastPathComponent.lowercased()
        let baseID = filename.replacingOccurrences(of: "_libretro", with: "")
        guard seen.insert(baseID).inserted else { continue }
        let meta = describeCore(id: baseID)
        results.append(RetroArchCore(id: baseID, name: meta.name, system: meta.system, path: file.path))
      }
    }
    return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  public static func launchArguments(for game: RetroArchGame, cores: [RetroArchCore], fullscreen: Bool = true) -> [String] {
    let fm = FileManager.default
    var args: [String] = fullscreen ? ["-f"] : []
    let resolvedCore: String?
    if let explicit = game.corePath, !explicit.isEmpty, explicit != "DETECT", fm.fileExists(atPath: explicit) {
      resolvedCore = explicit
    } else {
      let ext = URL(fileURLWithPath: game.romPath).pathExtension.lowercased()
      resolvedCore = matchCore(forExtension: ext, system: game.system, cores: cores)?.path
    }
    if let core = resolvedCore, fm.fileExists(atPath: game.romPath) {
      args.append(contentsOf: ["-L", core, game.romPath])
    }
    return args
  }

  public static func sanitizeThumbnailName(_ label: String) -> String {
    let forbidden = CharacterSet(charactersIn: "&*/:`<>?\\|\"")
    return String(label.unicodeScalars.map { forbidden.contains($0) ? "_" : Character($0) })
  }

  public static func friendlySystemName(from playlistName: String) -> String {
    let lower = playlistName.lowercased()
    if lower.contains("playstation portable") || lower == "psp" { return "PSP" }
    if lower.contains("playstation 2") || lower == "ps2" { return "PS2" }
    if lower.contains("playstation") || lower == "ps1" || lower == "psx" { return "PS1" }
    if lower.contains("game boy advance") || lower == "gba" { return "GBA" }
    if lower.contains("game boy color") || lower == "gbc" { return "GBC" }
    if lower.contains("game boy") || lower == "gb" { return "GB" }
    if lower.contains("super nintendo") || lower.contains("super famicom") || lower == "snes" { return "SNES" }
    if lower.contains("nintendo 64") || lower == "n64" { return "N64" }
    if lower.contains("nintendo 3ds") || lower == "3ds" { return "3DS" }
    if lower.contains("nintendo ds") || lower == "nds" { return "NDS" }
    if lower.contains("nintendo entertainment system") || lower.contains("famicom") || lower == "nes" { return "NES" }
    if lower.contains("gamecube") || lower.contains("wii") { return "GameCube / Wii" }
    if lower.contains("dreamcast") { return "Dreamcast" }
    if lower.contains("mega drive") || lower.contains("genesis") { return "MD / Genesis" }
    if lower.contains("fbneo") || lower.contains("mame") || lower.contains("arcade") || lower.contains("街机") { return "街机" }
    if lower.contains("dos") { return "DOS" }
    if lower.contains("j2me") || lower.contains("java") { return "Java" }
    return playlistName
  }

  private static func inferSystem(for rom: URL, root: URL) -> String? {
    let ext = rom.pathExtension.lowercased()
    let normalizedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
    let normalizedDir = rom.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
    let relative = normalizedDir.replacingOccurrences(of: normalizedRoot, with: "")
    var folderParts = [root.lastPathComponent.lowercased()]
    folderParts.append(contentsOf: relative.split(separator: "/").map { $0.lowercased() })
    let folderHint: String? = folderParts.reversed().compactMap { part -> String? in
      switch part {
      case "dos", "msdos", "dosbox": return "DOS"
      case "arcade", "fbneo", "mame", "cps", "neogeo", "街机": return "街机"
      case "j2me", "java": return "Java"
      case "snes", "sfc": return "SNES"
      case "nes", "fc": return "NES"
      case "gba": return "GBA"
      case "gb", "gbc": return "GB/GBC"
      case "ps1", "psx", "playstation": return "PS1"
      case "psp": return "PSP"
      case "nds": return "NDS"
      case "md", "genesis": return "MD / Genesis"
      default: return nil
      }
    }.first

    if ext == "zip" {
      return folderHint
    }
    if ext == "pbp", let folderHint, folderHint == "PS1" || folderHint == "PSP" {
      return folderHint
    }
    return extensionToSystem[ext]
  }

  private static func describeCore(id: String) -> (name: String, system: String) {
    if let known = knownCores.first(where: { id.hasPrefix($0.prefix) }) {
      return (known.name, known.system)
    }
    return (id.uppercased(), "RetroArch")
  }

  private static func matchCore(forExtension ext: String, system: String, cores: [RetroArchCore]) -> RetroArchCore? {
    for spec in knownCores where spec.system == system && spec.extensions.contains(ext) {
      if let installed = cores.first(where: { $0.id.hasPrefix(spec.prefix) }) {
        return installed
      }
    }
    if let bySystem = cores.first(where: { $0.system == system }) {
      return bySystem
    }
    for spec in knownCores where spec.extensions.contains(ext) {
      if let installed = cores.first(where: { $0.id.hasPrefix(spec.prefix) }) {
        return installed
      }
    }
    return nil
  }

  private static func parseConfig(at url: URL, dataDir: URL, home: URL) -> [String: String] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var values: [String: String] = [:]
    for rawLine in text.split(separator: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
      let key = line[..<eq].trimmingCharacters(in: .whitespaces)
      var val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
      if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
        val = String(val.dropFirst().dropLast())
      }
      if val.hasPrefix("~/") {
        val = home.appendingPathComponent(String(val.dropFirst(2))).path
      } else if val.hasPrefix(":/") {
        val = dataDir.appendingPathComponent(String(val.dropFirst(2))).path
      }
      if !val.isEmpty { values[key] = val }
    }
    return values
  }

  private struct LPLDocument: Decodable {
    struct Item: Decodable {
      let path: String
      let label: String?
      let core_path: String?
      let core_name: String?
      let db_name: String?
    }
    let default_core_path: String?
    let default_core_name: String?
    let items: [Item]?
  }

  private static func parsePlaylist(
    at url: URL, playlistName: String, thumbnailsDir: URL, cores: [RetroArchCore]
  ) -> [RetroArchGame] {
    guard let data = try? Data(contentsOf: url), data.count <= 16_000_000 else { return [] }
    let system = friendlySystemName(from: playlistName)

    if let doc = try? JSONDecoder().decode(LPLDocument.self, from: data), let items = doc.items {
      return items.compactMap { item -> RetroArchGame? in
        guard !item.path.isEmpty else { return nil }
        let title = (item.label?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
          ?? URL(fileURLWithPath: item.path).deletingPathExtension().lastPathComponent
        let chosenCorePath = usableCore(item.core_path) ?? usableCore(doc.default_core_path)
        let chosenCoreName = usableCore(item.core_name) ?? usableCore(doc.default_core_name)
          ?? chosenCorePath.map { describeCore(id: URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased().replacingOccurrences(of: "_libretro", with: "")).name }
          ?? ""
        let dbPlaylist = item.db_name.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? playlistName
        let artwork = resolveThumbnail(label: title, playlistNames: [dbPlaylist, playlistName], thumbnailsDir: thumbnailsDir)
        return RetroArchGame(
          id: "lpl:\(playlistName):\(item.path)",
          title: title,
          romPath: item.path,
          system: system,
          playlistName: dbPlaylist,
          corePath: chosenCorePath,
          coreName: chosenCoreName,
          artworkPath: artwork
        )
      }
    }

    // Fallback: legacy 6-line text .lpl format
    guard let text = String(data: data, encoding: .utf8) else { return [] }
    let lines = text.components(separatedBy: .newlines)
    var games: [RetroArchGame] = []
    var idx = 0
    while idx + 5 < lines.count {
      let path = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
      let label = lines[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
      let corePath = usableCore(lines[idx + 2].trimmingCharacters(in: .whitespacesAndNewlines))
      let coreName = usableCore(lines[idx + 3].trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
      idx += 6
      guard !path.isEmpty else { continue }
      let title = label.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : label
      let artwork = resolveThumbnail(label: title, playlistNames: [playlistName], thumbnailsDir: thumbnailsDir)
      games.append(RetroArchGame(
        id: "lpl:\(playlistName):\(path)",
        title: title,
        romPath: path,
        system: system,
        playlistName: playlistName,
        corePath: corePath,
        coreName: coreName,
        artworkPath: artwork
      ))
    }
    return games
  }

  private static func usableCore(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty, trimmed.uppercased() != "DETECT"
    else { return nil }
    return trimmed
  }

  private static func resolveThumbnail(label: String, playlistNames: [String], thumbnailsDir: URL) -> String? {
    let fm = FileManager.default
    let safe = sanitizeThumbnailName(label)
    for playlist in playlistNames where !playlist.isEmpty {
      for kind in ["Named_Boxarts", "Named_Titles", "Named_Snaps"] {
        for ext in ["png", "jpg", "jpeg"] {
          let file = thumbnailsDir.appendingPathComponent(playlist).appendingPathComponent(kind).appendingPathComponent("\(safe).\(ext)")
          if fm.fileExists(atPath: file.path) { return file.path }
        }
      }
    }
    return nil
  }

  private static func resolveSidecarOrThumbnail(rom: URL, title: String, system: String, thumbnailsDir: URL) -> String? {
    let fm = FileManager.default
    let dir = rom.deletingLastPathComponent()
    for ext in ["png", "jpg", "jpeg"] {
      let sidecar = dir.appendingPathComponent("\(title).\(ext)")
      if fm.fileExists(atPath: sidecar.path) { return sidecar.path }
    }
    return resolveThumbnail(label: title, playlistNames: [system], thumbnailsDir: thumbnailsDir)
  }

  private static func scanROMFiles(in root: URL, maxDepth: Int) -> [URL] {
    guard maxDepth >= 0 else { return [] }
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
    ) else { return [] }
    var found: [URL] = []
    for entry in entries {
      let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
      if values?.isDirectory == true {
        if entry.pathExtension.lowercased() == "app" { continue }
        found.append(contentsOf: scanROMFiles(in: entry, maxDepth: maxDepth - 1))
      } else {
        let ext = entry.pathExtension.lowercased()
        if ext == "zip" || extensionToSystem[ext] != nil {
          found.append(entry)
        }
      }
    }
    return found
  }
}
