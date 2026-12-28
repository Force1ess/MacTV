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

  /// Matches Apple's macOS icon grid (~82.8% optical squircle inside a 256x256 canvas with subtle elevation shadow)
  /// so custom plugin icons align pixel-for-pixel with native macOS .app icons.
  private static func squircleEmblem(top: NSColor, bottom: NSColor, drawSymbol: (NSRect) -> Void) -> NSImage {
    let size = NSSize(width: 256, height: 256)
    let image = NSImage(size: size)
    image.lockFocus()
    defer { image.unlockFocus() }

    let insetRect = NSRect(x: 22, y: 22, width: 212, height: 212)
    let path = NSBezierPath(roundedRect: insetRect, xRadius: 47, yRadius: 47)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowOffset = NSSize(width: 0, height: -4)
    shadow.shadowBlurRadius = 10
    shadow.set()
    bottom.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)
    drawSymbol(insetRect)
    NSGraphicsContext.restoreGraphicsState()

    // Subtle 1px inner rim highlight like native macOS Sequoia icons
    NSColor.white.withAlphaComponent(0.16).setStroke()
    path.lineWidth = 1.5
    path.stroke()
    return image
  }

  static let iptvEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.12, green: 0.22, blue: 0.46, alpha: 1),
    bottom: NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.18, alpha: 1)
  ) { rect in
    // Sleek Apple TV+ / Live Broadcast icon: deep midnight indigo with luminous cyan broadcast arcs + crisp center glyph
    let glow = NSGradient(
      starting: NSColor(calibratedRed: 0.14, green: 0.68, blue: 1.0, alpha: 0.36),
      ending: NSColor(calibratedRed: 0.14, green: 0.68, blue: 1.0, alpha: 0.0)
    )
    glow?.draw(in: NSBezierPath(ovalIn: rect.insetBy(dx: -10, dy: -10)), relativeCenterPosition: NSPoint(x: 0.0, y: 0.15))

    let center = NSPoint(x: 128, y: 128)
    // Symmetric broadcast signal arcs left & right
    for (radius, alpha) in [(48.0, 0.92), (72.0, 0.48)] {
      NSColor(calibratedRed: 0.42, green: 0.84, blue: 1.0, alpha: alpha).setStroke()
      let leftArc = NSBezierPath()
      leftArc.appendArc(withCenter: center, radius: radius, startAngle: 142, endAngle: 218, clockwise: false)
      leftArc.lineWidth = 10
      leftArc.lineCapStyle = .round
      leftArc.stroke()

      let rightArc = NSBezierPath()
      rightArc.appendArc(withCenter: center, radius: radius, startAngle: -38, endAngle: 38, clockwise: false)
      rightArc.lineWidth = 10
      rightArc.lineCapStyle = .round
      rightArc.stroke()
    }

    // Crisp luminous center broadcast disc with white play symbol
    let core = NSBezierPath(ovalIn: NSRect(x: 96, y: 96, width: 64, height: 64))
    NSGradient(
      starting: NSColor(calibratedRed: 0.24, green: 0.78, blue: 1.0, alpha: 1),
      ending: NSColor(calibratedRed: 0.06, green: 0.46, blue: 0.96, alpha: 1)
    )?.draw(in: core, angle: -90)

    let play = NSBezierPath()
    play.move(to: NSPoint(x: 120, y: 144))
    play.line(to: NSPoint(x: 120, y: 112))
    play.line(to: NSPoint(x: 146, y: 128))
    play.close()
    NSColor.white.setFill()
    play.fill()
  }

  static let youtubeEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
    bottom: NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.94, alpha: 1)
  ) { _ in
    let pill = NSBezierPath(roundedRect: NSRect(x: 54, y: 76, width: 148, height: 104), xRadius: 28, yRadius: 28)
    NSGradient(
      starting: NSColor(calibratedRed: 1.0, green: 0.08, blue: 0.08, alpha: 1),
      ending: NSColor(calibratedRed: 0.84, green: 0.02, blue: 0.04, alpha: 1)
    )?.draw(in: pill, angle: -90)

    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: 112, y: 150))
    tri.line(to: NSPoint(x: 112, y: 106))
    tri.line(to: NSPoint(x: 152, y: 128))
    tri.close()
    NSColor.white.setFill()
    tri.fill()
  }

  static let neteaseEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.94, green: 0.13, blue: 0.17, alpha: 1),
    bottom: NSColor(calibratedRed: 0.72, green: 0.03, blue: 0.08, alpha: 1)
  ) { rect in
    let sheen = NSGradient(
      starting: NSColor.white.withAlphaComponent(0.18),
      ending: NSColor.white.withAlphaComponent(0.0)
    )
    sheen?.draw(in: NSBezierPath(roundedRect: rect, xRadius: 47, yRadius: 47), relativeCenterPosition: NSPoint(x: -0.25, y: 0.65))

    NSColor.white.setStroke()
    let mark = NSBezierPath()
    mark.lineWidth = 13.5
    mark.lineCapStyle = .round
    mark.lineJoinStyle = .round
    mark.appendArc(withCenter: NSPoint(x: 126, y: 120), radius: 54, startAngle: 124, endAngle: 416, clockwise: false)
    mark.stroke()

    let stem = NSBezierPath()
    stem.lineWidth = 13.5
    stem.lineCapStyle = .round
    stem.lineJoinStyle = .round
    stem.move(to: NSPoint(x: 156, y: 184))
    stem.curve(to: NSPoint(x: 124, y: 177), controlPoint1: NSPoint(x: 146, y: 194), controlPoint2: NSPoint(x: 129, y: 190))
    stem.curve(to: NSPoint(x: 138, y: 115), controlPoint1: NSPoint(x: 116, y: 160), controlPoint2: NSPoint(x: 145, y: 138))
    stem.curve(to: NSPoint(x: 106, y: 112), controlPoint1: NSPoint(x: 133, y: 94), controlPoint2: NSPoint(x: 106, y: 94))
    stem.curve(to: NSPoint(x: 133, y: 134), controlPoint1: NSPoint(x: 106, y: 128), controlPoint2: NSPoint(x: 120, y: 137))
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
