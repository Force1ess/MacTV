import AppKit
import CoreText
import MTVCore
import SwiftUI

/// Reproducible Mock Showcase & documentation screenshot generator.
/// Explicit diagnostic mode: uses 100% locally generated original artwork and mock metadata.
/// Zero user library access, zero credentials, zero network requests.
@MainActor enum DocumentationPreview {
  private struct PosterSpec {
    let title: String
    let enTitle: String
    let subtitle: String
    let overview: String
    let year: Int
    let isSeries: Bool
    let seasons: Int
    let episodes: Int
    let palette: [(CGFloat, CGFloat, CGFloat)]
    let accent: (CGFloat, CGFloat, CGFloat)
    let motif: Int
    let progress: Double?
    let watchedMinutesAgo: Double?
  }

  private static let librarySpecs: [PosterSpec] = [
    PosterSpec(title: "星海回响", enTitle: "Echoes of the Drift", subtitle: "2026",
      overview: "在木卫二冰层下的深海前哨，一次来自未知轨道的信号改变了所有人的归途。",
      year: 2026, isSeries: true, seasons: 2, episodes: 10,
      palette: [(0.05, 0.09, 0.18), (0.11, 0.28, 0.48), (0.04, 0.14, 0.24)],
      accent: (0.38, 0.85, 0.96), motif: 0, progress: 0.64, watchedMinutesAgo: 15),
    PosterSpec(title: "霓虹边境", enTitle: "Neon Meridian", subtitle: "2026",
      overview: "雨夜不熄的高架城邦里，两名独立机械师卷入了一场跨越街区的记忆追逐。",
      year: 2026, isSeries: true, seasons: 1, episodes: 12,
      palette: [(0.14, 0.04, 0.22), (0.48, 0.10, 0.36), (0.07, 0.06, 0.18)],
      accent: (0.98, 0.82, 0.22), motif: 1, progress: 0.38, watchedMinutesAgo: 90),
    PosterSpec(title: "静海灯塔", enTitle: "The Quiet Coast", subtitle: "2025",
      overview: "冬天来临前，守塔人与远道而来的气象记录员共同守望最后一场极昼潮汐。",
      year: 2025, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.06, 0.16, 0.20), (0.16, 0.44, 0.46), (0.05, 0.10, 0.14)],
      accent: (0.98, 0.72, 0.48), motif: 2, progress: 0.82, watchedMinutesAgo: 260),
    PosterSpec(title: "夜行特快", enTitle: "After Hours", subtitle: "2025",
      overview: "零点发车的环岛列车穿过山谷与雾海，车厢里的每位乘客都带着未寄出的信。",
      year: 2025, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.12, 0.07, 0.24), (0.34, 0.18, 0.44), (0.05, 0.04, 0.11)],
      accent: (0.95, 0.66, 0.42), motif: 3, progress: nil, watchedMinutesAgo: 1200),
    PosterSpec(title: "苍穹航线", enTitle: "Wild Horizons", subtitle: "2024",
      overview: "穿越高原云海与峡谷风洞的滑翔纪实，以 4K HDR 记录四季气流与群山轮廓。",
      year: 2024, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.18, 0.14, 0.06), (0.50, 0.36, 0.15), (0.10, 0.08, 0.04)],
      accent: (0.99, 0.84, 0.50), motif: 4, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "微光纪事", enTitle: "Summer Light", subtitle: "2024",
      overview: "海边小镇的旧胶片放映室在盛夏重开，串联起三代人的记忆与夏日重逢。",
      year: 2024, isSeries: true, seasons: 1, episodes: 8,
      palette: [(0.24, 0.10, 0.08), (0.64, 0.30, 0.18), (0.12, 0.06, 0.07)],
      accent: (1.00, 0.82, 0.56), motif: 5, progress: 0.22, watchedMinutesAgo: 420),
    PosterSpec(title: "轨道漫游", enTitle: "Orbit", subtitle: "2023",
      overview: "空间站维修工程师在通讯中断后的七十二小时里，依靠星图完成独自返航。",
      year: 2023, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.06, 0.09, 0.20), (0.18, 0.26, 0.52), (0.03, 0.05, 0.12)],
      accent: (0.62, 0.82, 1.00), motif: 0, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "雪原旅人", enTitle: "Northern Drift", subtitle: "2023",
      overview: "极圈铁路沿线的冬季人文纪录片，捕捉暴雪前后最安静的灯火与列车汽笛。",
      year: 2023, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.08, 0.15, 0.22), (0.24, 0.40, 0.54), (0.05, 0.09, 0.15)],
      accent: (0.85, 0.94, 1.00), motif: 2, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "林间风声", enTitle: "Canopy", subtitle: "2022",
      overview: "全年追踪雨林冠层光影与雾气流动的自然声景影像集。",
      year: 2022, isSeries: true, seasons: 1, episodes: 6,
      palette: [(0.05, 0.16, 0.11), (0.14, 0.42, 0.28), (0.04, 0.10, 0.07)],
      accent: (0.64, 0.95, 0.72), motif: 4, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "红移", enTitle: "Redshift", subtitle: "2025",
      overview: "射电望远镜阵列在沙漠深处捕获周期性脉冲，揭开尘封三十年的探测计划。",
      year: 2025, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.22, 0.06, 0.09), (0.54, 0.16, 0.20), (0.10, 0.04, 0.06)],
      accent: (1.00, 0.56, 0.48), motif: 1, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "云端剧场", enTitle: "Cloud Cinema", subtitle: "2024",
      overview: "高空热气球与复古声学胶片的跨界艺术短片合集。",
      year: 2024, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.11, 0.11, 0.26), (0.30, 0.26, 0.58), (0.06, 0.06, 0.14)],
      accent: (0.84, 0.76, 1.00), motif: 3, progress: nil, watchedMinutesAgo: nil),
    PosterSpec(title: "潮汐时刻", enTitle: "Tidal Hours", subtitle: "2026",
      overview: "用延时与水下摄影记录群岛二十四小时光影更替的视觉诗篇。",
      year: 2026, isSeries: false, seasons: 0, episodes: 0,
      palette: [(0.05, 0.18, 0.24), (0.10, 0.48, 0.58), (0.03, 0.10, 0.15)],
      accent: (0.52, 0.96, 0.92), motif: 5, progress: nil, watchedMinutesAgo: nil),
  ]

  private static var generatedRoot: URL?

  static func prepare(_ model: AppModel) throws {
    guard CommandLine.arguments.contains("--ui-smoke"), CommandLine.arguments.contains("--documentation-preview") else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("mactv-documentation-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    generatedRoot = root

    let useChinese = MetadataStore.prefersChinese
    var items: [MediaItem] = []
    let now = Date()

    for (index, spec) in librarySpecs.enumerated() {
      let folder = root.appendingPathComponent(String(index))
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let displayTitle = useChinese ? spec.title : spec.enTitle
      let tagText = spec.isSeries ? (useChinese ? "第 \(spec.seasons) 季" : "SEASON \(spec.seasons)") : "\(spec.year) · 4K HDR"
      try renderArtwork(
        to: folder.appendingPathComponent("poster.jpg"),
        width: 600, height: 900,
        title: displayTitle, eyebrow: tagText,
        palette: spec.palette, accent: spec.accent, motif: spec.motif, isLandscape: false
      )
      do {
        try renderArtwork(
          to: folder.appendingPathComponent("fanart.jpg"),
          width: 1920, height: 1080,
          title: "", eyebrow: "",
          palette: spec.palette, accent: spec.accent, motif: spec.motif, isLandscape: true
        )
      }
      let addedAt = now.addingTimeInterval(-Double(index) * 86_400)
      let posterURL = folder.appendingPathComponent("poster.jpg").absoluteString
      if spec.isSeries {
        let epCount = max(1, spec.episodes)
        for ep in 1...epCount {
          let epID = "documentation-\(index)-ep-\(ep)"
          let meta = LocalMediaMetadata(
            year: spec.year, seriesTitle: displayTitle, seriesRoot: folder.path,
            season: max(1, spec.seasons), episode: ep, seriesOverview: spec.overview,
            seriesPoster: posterURL, hasSidecar: true, sourceReachable: true
          )
          items.append(MediaItem(
            id: epID, title: useChinese ? "第 \(ep) 集" : "Episode \(ep)",
            subtitle: useChinese ? "第 \(max(1, spec.seasons)) 季 · 第 \(ep) 集" : "S0\(max(1, spec.seasons))E\(String(format: "%02d", ep))",
            overview: spec.overview, poster: posterURL,
            url: folder.appendingPathComponent("ep\(ep).mp4").absoluteString,
            localMetadata: meta, addedAt: addedAt
          ))
          if ep == 1, let progress = spec.progress {
            let duration = 2760.0
            model.resumeStore.save(duration * progress, for: epID, source: "local", duration: duration)
          }
        }
      } else {
        let itemID = "documentation-\(index)"
        let meta = LocalMediaMetadata(year: spec.year, hasSidecar: true, sourceReachable: true)
        items.append(MediaItem(
          id: itemID, title: displayTitle,
          subtitle: "\(spec.year)",
          overview: spec.overview, poster: posterURL,
          url: folder.appendingPathComponent("movie.mp4").absoluteString,
          localMetadata: meta, addedAt: addedAt
        ))
        if let progress = spec.progress {
          let duration = 6420.0
          model.resumeStore.save(duration * progress, for: itemID, source: "local", duration: duration)
        }
      }
    }

    // Also render a crisp cinematic 16:9 frame for mock playback screenshot
    try renderPlaybackFrame(to: root.appendingPathComponent("player-frame.jpg"))

    model.mediaRoot = root.path
    model.library = items
    model.libraryCatalog = LibraryCatalog.build(items)
    model.applyLibraryBrowse(LibraryBrowseOptions(kind: .all, order: .lastWatched, reversed: false))
    model.setupGuideVisible = false
    model.notice = nil
    model.navigate(.home)
  }

  static func captureReadmeScreenshots(model: AppModel, window: NSWindow, outputDirectory: URL) async {
    try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    let useChinese = MetadataStore.prefersChinese
    let root = generatedRoot ?? FileManager.default.temporaryDirectory

    func settle(_ ms: Int = 550) async {
      try? await Task.sleep(for: .milliseconds(ms))
    }

    // Ensure full navigation tabs (including Quark) are visible for showcase consistency
    model.navigationTabs = [.home, .library, .bilibili, .quark, .settings]

    // 1. Home screenshot (zh-CN or en)
    model.navigate(.home)
    model.focus.select(row: 0, column: 0)
    await settle(700)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent(useChinese ? "home.zh-CN.png" : "home.en.png"))
    if !useChinese { return }

    // 2. Library poster wall screenshot (showing sleek header, deduped series, subtle progress bars, last-watched sort)
    model.navigate(.library)
    model.applyLibraryBrowse(LibraryBrowseOptions(kind: .all, order: .lastWatched, reversed: false))
    model.focus.select(row: 0, column: 1)
    await settle(700)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("library.png"))

    // 3. Bilibili Mock Showcase screenshot
    if let bili = model.plugins.first(where: { $0.id == "mtv.bilibili" }) {
      let biliFolder = root.appendingPathComponent("bili-mock")
      try? FileManager.default.createDirectory(at: biliFolder, withIntermediateDirectories: true)
      let biliCards: [(String, String, [(CGFloat, CGFloat, CGFloat)], (CGFloat, CGFloat, CGFloat), Int)] = [
        ("客厅 4K HDR 观影体验：用 Mac mini 打造极简影院", "极客影音志 · 14:28", [(0.08, 0.14, 0.26), (0.18, 0.38, 0.62), (0.04, 0.08, 0.16)], (0.42, 0.88, 0.98), 0),
        ("杜比视界与高帧率实测：大屏解码细节全解析", "像素实验室 · 19:05", [(0.20, 0.06, 0.24), (0.52, 0.14, 0.38), (0.08, 0.04, 0.14)], (0.98, 0.72, 0.36), 1),
        ("从零整理家庭 NAS 影片库：海报墙与剧集规范", "数码收纳所 · 11:42", [(0.06, 0.20, 0.18), (0.16, 0.48, 0.42), (0.04, 0.12, 0.11)], (0.64, 0.96, 0.80), 2),
        ("深海声景 4K 60fps：适合客厅放空的自然纪录", "远行影像 · 32:10", [(0.05, 0.12, 0.22), (0.14, 0.34, 0.52), (0.03, 0.07, 0.14)], (0.70, 0.90, 1.00), 5),
        ("电视音箱低音量救星：响度均衡与软件增益原理", "声学笔记 · 08:54", [(0.24, 0.12, 0.06), (0.58, 0.32, 0.14), (0.12, 0.07, 0.04)], (1.00, 0.84, 0.46), 4),
        ("极简桌面与电视双模式：Mac 客厅布线分享", "生活设计局 · 16:15", [(0.14, 0.12, 0.24), (0.36, 0.28, 0.52), (0.08, 0.06, 0.14)], (0.86, 0.78, 1.00), 3),
        ("周末片单推荐：五部画质惊艳的科幻动画精选", "银幕漫游 · 12:30", [(0.18, 0.06, 0.14), (0.48, 0.16, 0.28), (0.08, 0.04, 0.08)], (1.00, 0.54, 0.62), 1),
        ("经典胶片修复幕后：4K 扫描与色彩还原流程", "光影工坊 · 22:08", [(0.14, 0.16, 0.10), (0.34, 0.42, 0.22), (0.07, 0.09, 0.05)], (0.90, 0.96, 0.62), 4),
      ]
      var mockOnline: [MediaItem] = []
      for (i, card) in biliCards.enumerated() {
        let imgURL = biliFolder.appendingPathComponent("b\(i).jpg")
        try? renderArtwork(to: imgURL, width: 640, height: 360, title: "", eyebrow: "",
          palette: card.2, accent: card.3, motif: card.4, isLandscape: true)
        mockOnline.append(MediaItem(id: "mock-bili-\(i)", title: card.0, subtitle: card.1,
          overview: "", poster: imgURL.absoluteString, source: "mtv.bilibili"))
      }
      model.presentDocumentationModule(bili, items: mockOnline, channel: .home, navColumn: 2)
      await settle(650)
      UISmoke.capture(window, to: outputDirectory.appendingPathComponent("bilibili.png"))
    }

    // 4. Quark Mock Showcase screenshot
    if let quark = model.plugins.first(where: { $0.id == "mtv.quark" }) {
      let quarkFolder = root.appendingPathComponent("quark-mock")
      try? FileManager.default.createDirectory(at: quarkFolder, withIntermediateDirectories: true)
      var mockQuark: [MediaItem] = [
        MediaItem(id: "mock-q-0", title: "4K 电影收藏", subtitle: "文件夹", overview: "", source: "mtv.quark", kind: .folder),
        MediaItem(id: "mock-q-1", title: "剧集与动画", subtitle: "文件夹", overview: "", source: "mtv.quark", kind: .folder),
        MediaItem(id: "mock-q-2", title: "自然纪录片 HDR", subtitle: "文件夹", overview: "", source: "mtv.quark", kind: .folder),
        MediaItem(id: "mock-q-3", title: "旅行相册 2026", subtitle: "文件夹", overview: "", source: "mtv.quark", kind: .folder),
      ]
      let videos: [(String, String, [(CGFloat, CGFloat, CGFloat)], (CGFloat, CGFloat, CGFloat), Int)] = [
        ("星海回响.S02E01.4K.HDR.mkv", "4.8 GB", [(0.05, 0.09, 0.18), (0.11, 0.28, 0.48), (0.04, 0.14, 0.24)], (0.38, 0.85, 0.96), 0),
        ("静海灯塔.2025.2160p.Remux.mkv", "18.6 GB", [(0.06, 0.16, 0.20), (0.16, 0.44, 0.46), (0.05, 0.10, 0.14)], (0.98, 0.72, 0.48), 2),
        ("苍穹航线.4K.60fps.mkv", "9.2 GB", [(0.18, 0.14, 0.06), (0.50, 0.36, 0.15), (0.10, 0.08, 0.04)], (0.99, 0.84, 0.50), 4),
        ("夜行特快.2025.1080p.mkv", "3.4 GB", [(0.12, 0.07, 0.24), (0.34, 0.18, 0.44), (0.05, 0.04, 0.11)], (0.95, 0.66, 0.42), 3),
      ]
      for (i, v) in videos.enumerated() {
        let imgURL = quarkFolder.appendingPathComponent("q\(i).jpg")
        try? renderArtwork(to: imgURL, width: 640, height: 360, title: "", eyebrow: "",
          palette: v.2, accent: v.3, motif: v.4, isLandscape: true)
        mockQuark.append(MediaItem(id: "mock-qv-\(i)", title: v.0, subtitle: v.1, overview: "", poster: imgURL.absoluteString, source: "mtv.quark", kind: .video))
      }
      model.presentDocumentationModule(quark, items: mockQuark, navColumn: 3)
      await settle(650)
      UISmoke.capture(window, to: outputDirectory.appendingPathComponent("quark.png"))
    }

    // 5. Player Mock Showcase screenshot (cinematic frame + sleek bar + 140% volume boost HUD)
    let playerItem = MediaItem(
      id: "mock-player",
      title: "星海回响 · 第 2 季 第 1 集",
      subtitle: "2026 · 4K HDR · 原画",
      overview: "",
      source: "local"
    )
    model.playbackRetryItem = playerItem
    model.playbackTitle = playerItem.title
    model.elapsed = 1482
    model.duration = 2860
    model.paused = false
    model.playbackVolume = 1.4
    model.playerVolumeHUDVisible = true
    model.playerControlsVisible = true
    model.playerButton = 1
    model.documentationPlayerBackdrop = root.appendingPathComponent("player-frame.jpg").absoluteString
    await settle(650)
    UISmoke.capture(window, to: outputDirectory.appendingPathComponent("player.png"))
    model.stopPlayback()
  }

  private static func renderArtwork(
    to url: URL, width: Int, height: Int,
    title: String, eyebrow: String,
    palette: [(CGFloat, CGFloat, CGFloat)], accent: (CGFloat, CGFloat, CGFloat),
    motif: Int, isLandscape: Bool
  ) throws {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let w = CGFloat(width), h = CGFloat(height)
    let colors = palette.map { CGColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) } as CFArray
    if let grad = CGGradient(colorsSpace: ctx.colorSpace, colors: colors, locations: [0, 0.55, 1]) {
      ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
    }

    // Soft atmospheric glow
    let glowColors = [
      CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.42),
      CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: ctx.colorSpace, colors: glowColors, locations: [0, 1]) {
      let center = CGPoint(x: w * (motif % 2 == 0 ? 0.68 : 0.34), y: h * 0.60)
      ctx.drawRadialGradient(radial, startCenter: center, startRadius: 4, endCenter: center, endRadius: max(w, h) * 0.52, options: [])
    }

    // Diverse geometric motifs
    ctx.saveGState()
    switch motif % 6 {
    case 0: // Orbital rings + planet
      let c = CGPoint(x: w * 0.58, y: h * 0.58)
      let r = min(w, h) * 0.24
      ctx.setFillColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.85))
      ctx.fillEllipse(in: CGRect(x: c.x - r * 0.55, y: c.y - r * 0.55, width: r * 1.1, height: r * 1.1))
      ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
      ctx.setLineWidth(2.5)
      for scale in [1.1, 1.55, 2.05] as [CGFloat] {
        ctx.strokeEllipse(in: CGRect(x: c.x - r * scale, y: c.y - r * scale * 0.42, width: r * scale * 2, height: r * scale * 0.84))
      }
    case 1: // Cyberpunk neon skyline & light beams
      ctx.setFillColor(CGColor(red: 0.04, green: 0.03, blue: 0.09, alpha: 0.78))
      for i in 0..<10 {
        let bw = w / 10
        let bh = h * CGFloat(0.24 + Double((i * 37 + 13) % 28) / 100.0)
        ctx.fill(CGRect(x: CGFloat(i) * bw, y: 0, width: bw - 4, height: bh))
      }
      ctx.setStrokeColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.75))
      ctx.setLineWidth(3)
      ctx.move(to: CGPoint(x: w * 0.12, y: h * 0.44)); ctx.addLine(to: CGPoint(x: w * 0.88, y: h * 0.74)); ctx.strokePath()
      ctx.setStrokeColor(CGColor(red: 0.35, green: 0.92, blue: 1, alpha: 0.55))
      ctx.move(to: CGPoint(x: w * 0.20, y: h * 0.38)); ctx.addLine(to: CGPoint(x: w * 0.85, y: h * 0.62)); ctx.strokePath()
    case 2: // Coastal horizon + lighthouse beam
      ctx.setFillColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.9))
      let sunR = min(w, h) * 0.14
      ctx.fillEllipse(in: CGRect(x: w * 0.5 - sunR, y: h * 0.48 - sunR, width: sunR * 2, height: sunR * 2))
      ctx.setFillColor(CGColor(red: 0.03, green: 0.07, blue: 0.11, alpha: 0.72))
      ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.44))
      ctx.setFillColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.22))
      for row in 0..<6 {
        let rw = w * CGFloat(0.36 - Double(row) * 0.04)
        ctx.fill(CGRect(x: (w - rw) / 2, y: h * (0.40 - CGFloat(row) * 0.055), width: rw, height: 5))
      }
    case 3: // Diagonal cinema light bars
      for i in 0..<5 {
        ctx.setFillColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.12 + CGFloat(i) * 0.04))
        let path = CGMutablePath()
        let x0 = w * (0.12 + CGFloat(i) * 0.16)
        path.move(to: CGPoint(x: x0, y: 0))
        path.addLine(to: CGPoint(x: x0 + w * 0.08, y: 0))
        path.addLine(to: CGPoint(x: x0 + w * 0.34, y: h))
        path.addLine(to: CGPoint(x: x0 + w * 0.26, y: h))
        path.closeSubpath()
        ctx.addPath(path); ctx.fillPath()
      }
    case 4: // Layered mountain ridges
      for layer in 0..<4 {
        let path = CGMutablePath()
        path.move(to: .zero)
        let baseY = h * CGFloat(0.16 + Double(layer) * 0.10)
        for step in 0...10 {
          let x = w * CGFloat(step) / 10
          let y = baseY + h * CGFloat(sin(Double(step + layer * 2) * 1.15)) * 0.07
          path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: w, y: 0)); path.closeSubpath()
        let shade = CGFloat(0.04 + Double(3 - layer) * 0.03)
        ctx.setFillColor(CGColor(red: shade, green: shade * 1.1, blue: shade * 1.3, alpha: 0.72))
        ctx.addPath(path); ctx.fillPath()
      }
    default: // Warm concentric twilight waves
      let c = CGPoint(x: w * 0.5, y: h * 0.52)
      for ring in (1...5).reversed() {
        let r = min(w, h) * CGFloat(ring) * 0.11
        ctx.setFillColor(CGColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.11))
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
      }
    }
    ctx.restoreGState()

    // Bottom dark vignette for crisp poster typography
    if !isLandscape && !title.isEmpty {
      let vig = [CGColor(red: 0, green: 0, blue: 0, alpha: 0.86), CGColor(red: 0, green: 0, blue: 0, alpha: 0.0)] as CFArray
      if let vg = CGGradient(colorsSpace: ctx.colorSpace, colors: vig, locations: [0, 1]) {
        ctx.drawLinearGradient(vg, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h * 0.44), options: [])
      }
      drawText(ctx, text: eyebrow, x: 42, y: 128, size: 22, weight: .semibold, alpha: 0.76)
      drawText(ctx, text: title, x: 42, y: 54, size: title.count > 10 ? 44 : 56, weight: .bold, alpha: 0.96)
    }

    guard let img = ctx.makeImage(),
      let data = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
    else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url, options: .atomic)
  }

  private static func renderPlaybackFrame(to url: URL) throws {
    let width = 1920, height = 1080
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let w = CGFloat(width), h = CGFloat(height)
    let bg = [CGColor(red: 0.02, green: 0.05, blue: 0.11, alpha: 1),
              CGColor(red: 0.07, green: 0.17, blue: 0.28, alpha: 1),
              CGColor(red: 0.02, green: 0.04, blue: 0.08, alpha: 1)] as CFArray
    if let grad = CGGradient(colorsSpace: ctx.colorSpace, colors: bg, locations: [0, 0.52, 1]) {
      ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
    }
    // Cinematic orbital station glow + horizon
    let glow = [CGColor(red: 0.35, green: 0.82, blue: 0.96, alpha: 0.48), CGColor(red: 0.35, green: 0.82, blue: 0.96, alpha: 0)] as CFArray
    if let rg = CGGradient(colorsSpace: ctx.colorSpace, colors: glow, locations: [0, 1]) {
      let c = CGPoint(x: w * 0.54, y: h * 0.56)
      ctx.drawRadialGradient(rg, startCenter: c, startRadius: 12, endCenter: c, endRadius: 560, options: [])
    }
    ctx.setFillColor(CGColor(red: 0.72, green: 0.94, blue: 1.0, alpha: 0.92))
    ctx.fillEllipse(in: CGRect(x: w * 0.54 - 92, y: h * 0.56 - 92, width: 184, height: 184))
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(4)
    ctx.strokeEllipse(in: CGRect(x: w * 0.54 - 420, y: h * 0.56 - 110, width: 840, height: 220))
    // Subtle letterbox bars for authentic movie frame feel
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.95))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: 84))
    ctx.fill(CGRect(x: 0, y: h - 84, width: w, height: 84))
    // Subtle crisp subtitle placed comfortably above the control bar
    drawCenteredText(ctx, text: "信号来自冰层下方三千米处——它仍在回应。", centerX: w / 2, y: 345, size: 36, weight: .medium, alpha: 0.94)
    guard let img = ctx.makeImage(),
      let data = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
    else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url, options: .atomic)
  }

  private static func drawText(_ ctx: CGContext, text: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(white: 1, alpha: alpha)
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
  }

  private static func drawCenteredText(_ ctx: CGContext, text: String, centerX: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(white: 1, alpha: alpha)
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let bounds = CTLineGetBoundsWithOptions(line, [])
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: centerX - bounds.width / 2, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
  }
}
