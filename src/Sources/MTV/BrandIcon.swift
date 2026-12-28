import AppKit
import MTVCore

@MainActor enum BrandIcon {
  private static let bundledImages: [String: NSImage] = {
    guard let root = Bundle.main.resourceURL?.appendingPathComponent("BrandIcons") else { return [:] }
    return ["mtv.bilibili": ["bilibili.png", "bilibili.jpg"], "mtv.quark": ["quark.ico"]].reduce(into: [:]) { result, entry in
      for filename in entry.value {
        if let image = NSImage(contentsOf: root.appendingPathComponent(filename)) {
          result[entry.key] = image
          break
        }
      }
    }
  }()
  private static var appIconCache: [String: NSImage] = [:]
  private static var pathIconCache: [String: NSImage] = [:]

  /// Iconic RetroArch pixel Space Invader emblem (used cleanly when RetroArch.app isn't installed yet).
  static let retroArchEmblem: NSImage = {
    let size = NSSize(width: 256, height: 256)
    let image = NSImage(size: size)
    image.lockFocus()
    defer { image.unlockFocus() }

    // Sleek dark slate squircle background
    let bgRect = NSRect(origin: .zero, size: size)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 56, yRadius: 56)
    let gradient = NSGradient(
      starting: NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.25, alpha: 1),
      ending: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.13, alpha: 1)
    )
    gradient?.draw(in: bgPath, angle: -90)

    // Classic 11x8 Space Invader pixel matrix (RetroArch icon silhouette)
    let rows = [
      "..X.....X..",
      "...X...X...",
      "..XXXXXXX..",
      ".XX.XXX.XX.",
      "XXXXXXXXXXX",
      "X.XXXXXXX.X",
      "X.X.....X.X",
      "...XX.XX..."
    ]
    let cell: CGFloat = 15
    let totalW = CGFloat(11) * cell
    let totalH = CGFloat(rows.count) * cell
    let originX = (size.width - totalW) / 2
    let originY = (size.height - totalH) / 2

    NSColor.white.setFill()
    for (rIdx, row) in rows.enumerated() {
      let y = originY + CGFloat(rows.count - 1 - rIdx) * cell
      for (cIdx, ch) in row.enumerated() where ch == "X" {
        let x = originX + CGFloat(cIdx) * cell
        NSRect(x: x, y: y, width: cell + 0.5, height: cell + 0.5).fill()
      }
    }
    return image
  }()

  private static func squircleEmblem(top: NSColor, bottom: NSColor, drawSymbol: (NSRect) -> Void) -> NSImage {
    let size = NSSize(width: 256, height: 256)
    let image = NSImage(size: size)
    image.lockFocus()
    defer { image.unlockFocus() }
    let rect = NSRect(origin: .zero, size: size)
    let path = NSBezierPath(roundedRect: rect, xRadius: 56, yRadius: 56)
    NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)
    drawSymbol(rect)
    return image
  }

  static let iptvEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.11, green: 0.64, blue: 1.0, alpha: 1),
    bottom: NSColor(calibratedRed: 0.03, green: 0.24, blue: 0.68, alpha: 1)
  ) { rect in
    // Soft top-left ambient light sheen
    let sheen = NSGradient(
      starting: NSColor.white.withAlphaComponent(0.22),
      ending: NSColor.white.withAlphaComponent(0.0)
    )
    sheen?.draw(in: NSBezierPath(roundedRect: rect, xRadius: 56, yRadius: 56), relativeCenterPosition: NSPoint(x: -0.3, y: 0.6))

    // Modern translucent glass TV screen body
    let bodyRect = NSRect(x: 42, y: 54, width: 172, height: 118)
    let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 28, yRadius: 28)
    NSColor.white.withAlphaComponent(0.18).setFill()
    bodyPath.fill()
    NSColor.white.setStroke()
    bodyPath.lineWidth = 11
    bodyPath.stroke()

    // Broadcast signal waves above top center
    let waveCenter = NSPoint(x: 128, y: 172)
    for (radius, alpha) in [(26.0, 0.95), (46.0, 0.62)] {
      let arc = NSBezierPath()
      arc.appendArc(withCenter: waveCenter, radius: radius, startAngle: 42, endAngle: 138, clockwise: false)
      arc.lineWidth = 9
      arc.lineCapStyle = .round
      NSColor.white.withAlphaComponent(alpha).setStroke()
      arc.stroke()
    }

    // Crisp "LIVE" indicator dot + rounded broadcast play mark inside TV screen
    NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.30, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 64, y: 138, width: 14, height: 14)).fill()

    let play = NSBezierPath()
    play.move(to: NSPoint(x: 112, y: 140))
    play.line(to: NSPoint(x: 112, y: 86))
    play.line(to: NSPoint(x: 158, y: 113))
    play.close()
    play.lineJoinStyle = .round
    NSColor.white.setFill()
    play.fill()
  }

  static let youtubeEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
    bottom: NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.94, alpha: 1)
  ) { _ in
    // Authentic crisp red YouTube rounded pill centered on clean light squircle
    let pill = NSBezierPath(roundedRect: NSRect(x: 38, y: 66, width: 180, height: 124), xRadius: 34, yRadius: 34)
    NSGradient(
      starting: NSColor(calibratedRed: 1.0, green: 0.08, blue: 0.08, alpha: 1),
      ending: NSColor(calibratedRed: 0.84, green: 0.02, blue: 0.04, alpha: 1)
    )?.draw(in: pill, angle: -90)

    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: 108, y: 156))
    tri.line(to: NSPoint(x: 108, y: 100))
    tri.line(to: NSPoint(x: 158, y: 128))
    tri.close()
    NSColor.white.setFill()
    tri.fill()
  }

  static let neteaseEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.95, green: 0.13, blue: 0.17, alpha: 1),
    bottom: NSColor(calibratedRed: 0.72, green: 0.03, blue: 0.08, alpha: 1)
  ) { rect in
    // Subtle gloss highlight
    let sheen = NSGradient(
      starting: NSColor.white.withAlphaComponent(0.18),
      ending: NSColor.white.withAlphaComponent(0.0)
    )
    sheen?.draw(in: NSBezierPath(roundedRect: rect, xRadius: 56, yRadius: 56), relativeCenterPosition: NSPoint(x: -0.25, y: 0.65))

    // Iconic NetEase Cloud Music flowing spiral-note mark (clean single continuous rounded stroke)
    NSColor.white.setStroke()
    let mark = NSBezierPath()
    mark.lineWidth = 16
    mark.lineCapStyle = .round
    mark.lineJoinStyle = .round

    // Outer open vinyl C-arc wrapping counter-clockwise from upper-right around bottom to right
    mark.appendArc(withCenter: NSPoint(x: 126, y: 118), radius: 66, startAngle: 124, endAngle: 416, clockwise: false)
    mark.stroke()

    // Inner rising treble-stem & spiral note curving from top down into the center loop
    let stem = NSBezierPath()
    stem.lineWidth = 16
    stem.lineCapStyle = .round
    stem.lineJoinStyle = .round
    stem.move(to: NSPoint(x: 162, y: 194))
    stem.curve(
      to: NSPoint(x: 124, y: 186),
      controlPoint1: NSPoint(x: 150, y: 206),
      controlPoint2: NSPoint(x: 130, y: 202)
    )
    stem.curve(
      to: NSPoint(x: 140, y: 112),
      controlPoint1: NSPoint(x: 114, y: 166),
      controlPoint2: NSPoint(x: 148, y: 140)
    )
    stem.curve(
      to: NSPoint(x: 102, y: 108),
      controlPoint1: NSPoint(x: 134, y: 88),
      controlPoint2: NSPoint(x: 102, y: 88)
    )
    stem.curve(
      to: NSPoint(x: 134, y: 134),
      controlPoint1: NSPoint(x: 102, y: 128),
      controlPoint2: NSPoint(x: 118, y: 138)
    )
    stem.stroke()
  }

  static let moonlightEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.14, green: 0.68, blue: 0.94, alpha: 1),
    bottom: NSColor(calibratedRed: 0.09, green: 0.18, blue: 0.36, alpha: 1)
  ) { _ in
    NSColor.white.setFill()
    let moon = NSBezierPath(ovalIn: NSRect(x: 64, y: 64, width: 128, height: 128))
    moon.fill()
    NSColor(calibratedRed: 0.11, green: 0.36, blue: 0.62, alpha: 1).setFill()
    let cutout = NSBezierPath(ovalIn: NSRect(x: 106, y: 88, width: 96, height: 96))
    cutout.fill()
  }

  static func image(_ pluginID: String) -> NSImage? { bundledImages[pluginID] }

  static func appIcon(forPath path: String) -> NSImage {
    if let cached = pathIconCache[path] { return cached }
    let icon = NSWorkspace.shared.icon(forFile: path)
    icon.size = NSSize(width: 128, height: 128)
    pathIconCache[path] = icon
    return icon
  }

  static func image(for plugin: PluginRecord) -> NSImage? {
    if let bundled = bundledImages[plugin.id] { return bundled }
    if plugin.id == "community.gallery" || plugin.manifest.nativeLibraries?.contains("photos") == true {
      let path = "/System/Applications/Photos.app"
      if FileManager.default.fileExists(atPath: path) { return appIcon(forPath: path) }
    }
    if plugin.id == "community.music" || plugin.manifest.nativeLibraries?.contains("music") == true {
      let path = "/System/Applications/Music.app"
      if FileManager.default.fileExists(atPath: path) { return appIcon(forPath: path) }
    }
    if plugin.id == "mtv.moonlight" {
      if let cached = appIconCache[MoonlightCatalog.bundleID] { return cached }
      if let appURL = MoonlightService.discoverApp() {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        appIconCache[MoonlightCatalog.bundleID] = icon
        return icon
      }
      return moonlightEmblem
    }
    if plugin.id == "mtv.iptv" { return iptvEmblem }
    if plugin.id == "mtv.youtube" { return youtubeEmblem }
    if plugin.id == "mtv.netease" { return neteaseEmblem }
    if plugin.id == "mtv.retroarch" {
      if let cached = appIconCache[RetroArchCatalog.bundleID] { return cached }
      if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RetroArchCatalog.bundleID)
        ?? RetroArchCatalog.discoverApp()
      {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        appIconCache[RetroArchCatalog.bundleID] = icon
        return icon
      }
      return retroArchEmblem
    }
    guard let bundleID = plugin.manifest.applicationLaunch?.bundleID, !bundleID.isEmpty else { return nil }
    if let cached = appIconCache[bundleID] { return cached }
    guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: appURL.path)
    appIconCache[bundleID] = icon
    return icon
  }
}
