import AppKit
import CoreText
import MTVCore
import SwiftUI

/// Reproducible Mock Showcase & documentation screenshot generator.
/// Uses curated showcase posters, backdrops, and feed cards stored in `docs/showcase`
/// (with zero real user library access, zero credentials, and zero live network calls).
@MainActor enum DocumentationPreview {
  private struct ShowcaseManifest: Decodable {
    struct LibraryEntry: Decodable {
      let slug: String
      let isSeries: Bool
      let titleZh: String
      let titleEn: String
      let year: Int
      let overviewZh: String
      let overviewEn: String
      let season: Int?
      let episodes: Int?
      let progress: Double?
      let watchedDaysAgo: Double?
      let addedDaysAgo: Double
      let poster: String
      let backdrop: String?
    }
    struct BilibiliEntry: Decodable {
      let id: String
      let title: String
      let subtitle: String
      let artwork: String
    }
    struct QuarkFolder: Decodable {
      let id: String
      let titleZh: String
      let titleEn: String
    }
    struct QuarkVideo: Decodable {
      let id: String
      let title: String
      let subtitle: String
      let artwork: String
    }
    struct QuarkSection: Decodable {
      let folders: [QuarkFolder]
      let videos: [QuarkVideo]
    }
    struct RetroArchEntry: Decodable {
      let id: String
      let titleZh: String
      let titleEn: String
      let system: String
      let core: String
      let artwork: String
    }
    struct PlayerSpec: Decodable {
      let titleZh: String
      let titleEn: String
      let overviewZh: String
      let overviewEn: String
      let subtitleZh: String
      let subtitleEn: String
      let artwork: String
      let position: Double
      let duration: Double
      let volume: Double
    }
    let schema: Int
    let heroSlug: String
    let player: PlayerSpec
    let library: [LibraryEntry]
    let bilibili: [BilibiliEntry]
    let quark: QuarkSection
    let retroarch: [RetroArchEntry]?
  }

  static var isActive: Bool {
    CommandLine.arguments.contains("--ui-smoke") && CommandLine.arguments.contains("--documentation-preview")
  }

  private static var generatedRoot: URL?
  private static var loadedManifest: ShowcaseManifest?
  private static var loadedShowcaseDir: URL?
  private static var preparedBilibili: [MediaItem] = []
  private static var preparedQuark: [MediaItem] = []
  private static var preparedRetroArch: RetroArchLibrarySnapshot = RetroArchLibrarySnapshot(appURL: nil, cores: [], games: [])

  static func locateShowcaseDirectory() -> URL? {
    let fm = FileManager.default
    let args = CommandLine.arguments
    if let idx = args.firstIndex(of: "--showcase-dir"), idx + 1 < args.count {
      let candidate = URL(fileURLWithPath: args[idx + 1])
      if fm.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) {
        return candidate
      }
    }
    if let resourceURL = Bundle.main.resourceURL {
      let bundled = resourceURL.appendingPathComponent("showcase")
      if fm.fileExists(atPath: bundled.appendingPathComponent("manifest.json").path) {
        return bundled
      }
    }
    let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("docs/showcase")
    if fm.fileExists(atPath: cwdCandidate.appendingPathComponent("manifest.json").path) {
      return cwdCandidate
    }
    var cursor = Bundle.main.bundleURL.deletingLastPathComponent()
    for _ in 0..<6 {
      let candidate = cursor.appendingPathComponent("docs/showcase")
      if fm.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) {
        return candidate
      }
      let parent = cursor.deletingLastPathComponent()
      if parent == cursor { break }
      cursor = parent
    }
    return nil
  }

  static func prepare(_ model: AppModel) throws {
    guard isActive else { return }
    let useChinese = MetadataStore.prefersChinese
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("mactv-documentation-" + UUID().uuidString, isDirectory: true)
      .appendingPathComponent(useChinese ? "客厅影音库" : "Living Room NAS", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    generatedRoot = root
    guard let showcaseDir = locateShowcaseDirectory(),
      let data = try? Data(contentsOf: showcaseDir.appendingPathComponent("manifest.json")),
      let manifest = try? JSONDecoder().decode(ShowcaseManifest.self, from: data)
    else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    loadedManifest = manifest
    loadedShowcaseDir = showcaseDir

    let fm = FileManager.default
    let now = Date()
    let defaultBackdropURL = manifest.library
      .first(where: { $0.slug == manifest.heroSlug && $0.backdrop != nil })
      .flatMap { $0.backdrop }
      .map { showcaseDir.appendingPathComponent($0) }

    var items: [MediaItem] = []
    var watchedQueue: [(daysAgo: Double, itemID: String, position: Double, duration: Double)] = []
    var heroItemTitle: String?

    for (index, entry) in manifest.library.enumerated() {
      let folder = root.appendingPathComponent(String(format: "%02d-%@", index, entry.slug))
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)

      let posterDest = folder.appendingPathComponent("poster.jpg")
      let posterSrc = showcaseDir.appendingPathComponent(entry.poster)
      if fm.fileExists(atPath: posterSrc.path) {
        try fm.copyItem(at: posterSrc, to: posterDest)
      }

      let fanartDest = folder.appendingPathComponent("fanart.jpg")
      if let backdropRel = entry.backdrop {
        let src = showcaseDir.appendingPathComponent(backdropRel)
        if fm.fileExists(atPath: src.path) {
          try fm.copyItem(at: src, to: fanartDest)
        }
      } else if let fallback = defaultBackdropURL, fm.fileExists(atPath: fallback.path) {
        try fm.copyItem(at: fallback, to: fanartDest)
      }

      let displayTitle = useChinese ? entry.titleZh : entry.titleEn
      let displayOverview = useChinese ? entry.overviewZh : entry.overviewEn
      if entry.slug == manifest.heroSlug { heroItemTitle = displayTitle }
      let addedAt = now.addingTimeInterval(-entry.addedDaysAgo * 86_400)
      let posterURL = posterDest.absoluteString

      if entry.isSeries {
        let season = max(1, entry.season ?? 1)
        let epCount = max(1, entry.episodes ?? 8)
        for ep in 1...epCount {
          let epID = "showcase-\(entry.slug)-ep-\(ep)"
          let meta = LocalMediaMetadata(
            year: entry.year, seriesTitle: displayTitle, seriesRoot: folder.path,
            season: season, episode: ep, seriesOverview: displayOverview,
            seriesPoster: posterURL, hasSidecar: true, sourceReachable: true
          )
          items.append(MediaItem(
            id: epID,
            title: useChinese ? "第 \(ep) 集" : "Episode \(ep)",
            subtitle: useChinese ? "第 \(season) 季 · 第 \(ep) 集" : "S\(String(format: "%02d", season))E\(String(format: "%02d", ep))",
            overview: displayOverview, poster: posterURL,
            url: folder.appendingPathComponent("ep\(ep).mp4").absoluteString,
            localMetadata: meta, addedAt: addedAt
          ))
          if ep == 1, let progress = entry.progress, progress > 0, let daysAgo = entry.watchedDaysAgo {
            let duration = 2760.0
            watchedQueue.append((daysAgo, epID, duration * progress, duration))
          }
        }
      } else {
        let itemID = "showcase-\(entry.slug)"
        let meta = LocalMediaMetadata(year: entry.year, hasSidecar: true, sourceReachable: true)
        items.append(MediaItem(
          id: itemID, title: displayTitle, subtitle: "\(entry.year)",
          overview: displayOverview, poster: posterURL,
          url: folder.appendingPathComponent("movie.mp4").absoluteString,
          localMetadata: meta, addedAt: addedAt
        ))
        if let progress = entry.progress, progress > 0, let daysAgo = entry.watchedDaysAgo {
          let duration = 6420.0
          watchedQueue.append((daysAgo, itemID, duration * progress, duration))
        }
      }
    }

    // Save resume timestamps from oldest to newest so `lastWatched` order matches our curated order.
    for watched in watchedQueue.sorted(by: { $0.daysAgo > $1.daysAgo }) {
      model.resumeStore.save(watched.position, for: watched.itemID, source: "local", duration: watched.duration)
      Thread.sleep(forTimeInterval: 0.005)
    }

    model.mediaRoot = root.path
    model.library = items
    model.libraryCatalog = LibraryCatalog.build(items)
    if let heroItemTitle {
      model.documentationHeroItem = model.libraryCatalog.root.first { $0.title == heroItemTitle }
    }
    model.applyLibraryBrowse(LibraryBrowseOptions(kind: .all, order: .lastWatched, reversed: false))
    model.setupGuideVisible = false
    model.notice = nil
    model.navigationTabs = [.home, .library, .bilibili, .quark, .settings]
    model.navigate(.home)
    model.focus.select(row: 0, column: 0)
    model.login.markDocumentationPreviewSignedIn(["mtv.bilibili", "mtv.quark"])

    // Prepare curated Bilibili & Quark items for both interactive preview and screenshot capture.
    preparedBilibili = manifest.bilibili.map { card in
      let artURL = showcaseDir.appendingPathComponent(card.artwork).absoluteString
      return MediaItem(id: card.id, title: card.title, subtitle: card.subtitle, overview: "", poster: artURL, source: "mtv.bilibili")
    }
    var quarkItems: [MediaItem] = manifest.quark.folders.map { folder in
      MediaItem(
        id: folder.id,
        title: useChinese ? folder.titleZh : folder.titleEn,
        subtitle: useChinese ? "文件夹" : "Folder",
        overview: "",
        source: "mtv.quark",
        kind: .folder
      )
    }
    quarkItems.append(contentsOf: manifest.quark.videos.map { video in
      let artURL = showcaseDir.appendingPathComponent(video.artwork).absoluteString
      return MediaItem(id: video.id, title: video.title, subtitle: video.subtitle, overview: "", poster: artURL, source: "mtv.quark", kind: .video)
    })
    preparedQuark = quarkItems
    let raGames: [RetroArchGame] = (manifest.retroarch ?? []).map { entry in
      RetroArchGame(
        id: entry.id,
        title: useChinese ? entry.titleZh : entry.titleEn,
        romPath: "/ROMs/\(entry.system)/\(entry.titleEn).rom",
        system: entry.system,
        playlistName: entry.system,
        corePath: "/Cores/\(entry.core.lowercased())_libretro.dylib",
        coreName: entry.core,
        artworkPath: showcaseDir.appendingPathComponent(entry.artwork).path
      )
    }
    let raCores: [RetroArchCore] = [
      RetroArchCore(id: "ppsspp", name: "PPSSPP", system: "PSP", path: "/Cores/ppsspp_libretro.dylib"),
      RetroArchCore(id: "swanstation", name: "SwanStation", system: "PS1", path: "/Cores/swanstation_libretro.dylib"),
      RetroArchCore(id: "mgba", name: "mGBA", system: "GBA", path: "/Cores/mgba_libretro.dylib"),
      RetroArchCore(id: "snes9x", name: "Snes9x", system: "SNES", path: "/Cores/snes9x_libretro.dylib")
    ]
    preparedRetroArch = RetroArchLibrarySnapshot(appURL: URL(fileURLWithPath: "/Applications/RetroArch.app"), cores: raCores, games: raGames)
    let showcaseApps = InstalledAppsCatalog.discover(includeSystemApps: true)
    let showcaseAppOrder = [
      "com.apple.Safari", "com.google.Chrome", "com.valvesoftware.steam",
      "com.colliderli.iina", "org.xbmc.kodi", "com.apple.TV",
      "com.apple.Music", "com.apple.Photos", "com.apple.podcasts",
      "com.apple.QuickTimePlayerX", "com.apple.AppStore", "com.apple.finder",
      "com.apple.iBooksX", "com.apple.Chess", "com.apple.Home",
      "com.apple.weather", "com.apple.systempreferences", "com.apple.Preview"
    ]
    let byBundleID = Dictionary(showcaseApps.map { ($0.bundleID.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    let curatedApps = showcaseAppOrder.compactMap { byBundleID[$0.lowercased()] }
    model.setDocumentationInstalledApps(curatedApps.isEmpty ? Array(showcaseApps.prefix(18)) : curatedApps)

    try renderPlaybackFrame(
      backdropURL: showcaseDir.appendingPathComponent(manifest.player.artwork),
      subtitle: useChinese ? manifest.player.subtitleZh : manifest.player.subtitleEn,
      to: root.appendingPathComponent("player-frame.jpg")
    )
  }

  static func applyInteractiveModule(_ plugin: PluginRecord, to model: AppModel) {
    let items: [MediaItem]
    let navCol: Int
    if plugin.id == "mtv.bilibili" {
      items = preparedBilibili
      navCol = 2
    } else if plugin.id == "mtv.quark" {
      items = preparedQuark
      navCol = 3
    } else if plugin.id == "mtv.retroarch" {
      model.setDocumentationRetroArch(snapshot: preparedRetroArch)
      items = preparedRetroArch.games.map { $0.toMediaItem() }
      navCol = 4
    } else {
      items = []
      navCol = 0
    }
    model.loading = false
    model.presentDocumentationModule(plugin, items: items, channel: model.bilibiliChannel, navColumn: navCol)
  }

  static func captureReadmeScreenshots(model: AppModel, window: NSWindow, outputDirectory: URL) async {
    guard let root = generatedRoot, let manifest = loadedManifest else { return }
    let useChinese = MetadataStore.prefersChinese
    try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    func settle(_ ms: UInt64 = 550) async {
      window.makeFirstResponder(nil)
      try? await Task.sleep(nanoseconds: ms * 1_000_000)
      window.makeFirstResponder(nil)
    }

    // Ensure full navigation tabs (including Quark & Games) are visible for showcase consistency
    model.navigationTabs = [.home, .library, .bilibili, .quark, .retroarch, .extensions, .settings]

    // 1. Home screenshot (zh-CN or en)
    model.stopPlayback()
    model.detail = nil
    model.navigate(.home)
    model.focus.select(row: 0, column: 0)
    await settle(750)
    let homeFilename = useChinese ? "home.zh-CN.png" : "home.en.png"
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent(homeFilename))
    if !useChinese { return }

    // 2. Library Poster Wall screenshot
    model.navigate(.library)
    model.applyLibraryBrowse(LibraryBrowseOptions(kind: .all, order: .lastWatched, reversed: false))
    model.focus.select(row: 0, column: 1)
    await settle(700)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("library.png"))

    // 3. Bilibili Showcase screenshot
    if let bili = model.plugins.first(where: { $0.id == "mtv.bilibili" }) {
      model.presentDocumentationModule(bili, items: preparedBilibili, channel: .home, navColumn: 2)
      await settle(700)
      UISmoke.capture(window, to: outputDirectory.appendingPathComponent("bilibili.png"))
    }

    // 4. Quark Showcase screenshot
    if let quark = model.plugins.first(where: { $0.id == "mtv.quark" }) {
      model.presentDocumentationModule(quark, items: preparedQuark, navColumn: 3)
      await settle(700)
      UISmoke.capture(window, to: outputDirectory.appendingPathComponent("quark.png"))
    }

    // 5. Player Showcase screenshot (real HD still + sleek bar + 140% volume boost HUD)
    let p = manifest.player
    let playerItem = MediaItem(
      id: "showcase-player",
      title: useChinese ? p.titleZh : p.titleEn,
      subtitle: useChinese ? p.overviewZh : p.overviewEn,
      overview: "",
      source: "local"
    )
    model.playbackRetryItem = playerItem
    model.playbackTitle = playerItem.title
    model.elapsed = p.position
    model.duration = p.duration
    model.paused = false
    model.playbackVolume = Float(p.volume)
    model.playerVolumeHUDVisible = true
    model.playerControlsVisible = true
    model.playerButton = 1
    model.documentationPlayerBackdrop = root.appendingPathComponent("player-frame.jpg").absoluteString
    await settle(700)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("player.png"))
    model.stopPlayback()

    // 6. RetroArch Showcase screenshot (classic PSP / PS1 / GBA / SNES boxarts + core badge + system tabs)
    if let raPlugin = model.plugins.first(where: { $0.id == "mtv.retroarch" }) {
      model.setDocumentationRetroArch(snapshot: preparedRetroArch)
      model.presentDocumentationModule(raPlugin, items: preparedRetroArch.games.map { $0.toMediaItem() }, navColumn: 4)
      await settle(750)
      UISmoke.capture(window, to: outputDirectory.appendingPathComponent("retroarch.png"))
    }

    // 7. All Installed Mac Apps & Extensions Tab screenshot
    model.navigate(.extensions)
    model.focus.select(row: 0, column: 5)
    await settle(700)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("apps.png"))

    // 8. Settings Showcase screenshot
    model.navigate(.settings)
    model.focus.select(row: 0, column: 6)
    await settle(650)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("settings.png"))
  }

  private static func renderPlaybackFrame(backdropURL: URL, subtitle: String, to url: URL) throws {
    let width = 1920, height = 1080
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let w = CGFloat(width), h = CGFloat(height)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

    if let nsImage = NSImage(contentsOf: backdropURL),
      let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      let srcW = CGFloat(cgImage.width), srcH = CGFloat(cgImage.height)
      let scale = max(w / srcW, h / srcH)
      let drawW = srcW * scale, drawH = srcH * scale
      let rect = CGRect(x: (w - drawW) / 2, y: (h - drawH) / 2, width: drawW, height: drawH)
      ctx.interpolationQuality = .high
      ctx.draw(cgImage, in: rect)
    }

    // Subtle cinematic vignette at top and bottom so HUD, subtitle, and player controls read effortlessly.
    let bottomGradColors = [CGColor(red: 0, green: 0, blue: 0, alpha: 0.78),
                            CGColor(red: 0, green: 0, blue: 0, alpha: 0.28),
                            CGColor(red: 0, green: 0, blue: 0, alpha: 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: ctx.colorSpace, colors: bottomGradColors, locations: [0, 0.42, 1]) {
      ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h * 0.52), options: [])
    }
    let topGradColors = [CGColor(red: 0, green: 0, blue: 0, alpha: 0.48),
                         CGColor(red: 0, green: 0, blue: 0, alpha: 0.0)] as CFArray
    if let grad = CGGradient(colorsSpace: ctx.colorSpace, colors: topGradColors, locations: [0, 1]) {
      ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.78), options: [])
    }

    drawCenteredSubtitle(ctx, text: subtitle, centerX: w / 2, y: 345, size: 38)

    guard let img = ctx.makeImage(),
      let data = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.90])
    else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url, options: .atomic)
  }

  private static func drawCenteredSubtitle(_ ctx: CGContext, text: String, centerX: CGFloat, y: CGFloat, size: CGFloat) {
    let font = NSFont.systemFont(ofSize: size, weight: .semibold)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.85)
    shadow.shadowBlurRadius = 10
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(white: 1, alpha: 0.96),
      .shadow: shadow
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let bounds = CTLineGetBoundsWithOptions(line, [])
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.9))
    ctx.textPosition = CGPoint(x: centerX - bounds.width / 2, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
  }
}
