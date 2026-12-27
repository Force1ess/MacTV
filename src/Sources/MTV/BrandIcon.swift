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
    top: NSColor(calibratedRed: 0.08, green: 0.56, blue: 0.96, alpha: 1),
    bottom: NSColor(calibratedRed: 0.04, green: 0.30, blue: 0.72, alpha: 1)
  ) { _ in
    NSColor.white.setStroke()
    NSColor.white.setFill()
    let screen = NSBezierPath(roundedRect: NSRect(x: 48, y: 66, width: 160, height: 110), xRadius: 20, yRadius: 20)
    screen.lineWidth = 14
    screen.stroke()
    let stand = NSBezierPath(roundedRect: NSRect(x: 92, y: 42, width: 72, height: 12), xRadius: 6, yRadius: 6)
    stand.fill()
    // Crisp play/live glyph inside screen
    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: 112, y: 146))
    tri.line(to: NSPoint(x: 112, y: 96))
    tri.line(to: NSPoint(x: 154, y: 121))
    tri.close()
    tri.fill()
  }

  static let youtubeEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.98, green: 0.14, blue: 0.14, alpha: 1),
    bottom: NSColor(calibratedRed: 0.76, green: 0.05, blue: 0.08, alpha: 1)
  ) { _ in
    NSColor.white.setFill()
    let tri = NSBezierPath()
    tri.move(to: NSPoint(x: 102, y: 174))
    tri.line(to: NSPoint(x: 102, y: 82))
    tri.line(to: NSPoint(x: 178, y: 128))
    tri.close()
    tri.fill()
  }

  static let neteaseEmblem: NSImage = squircleEmblem(
    top: NSColor(calibratedRed: 0.92, green: 0.14, blue: 0.16, alpha: 1),
    bottom: NSColor(calibratedRed: 0.68, green: 0.06, blue: 0.10, alpha: 1)
  ) { _ in
    NSColor.white.setStroke()
    NSColor.white.setFill()
    let outer = NSBezierPath(ovalIn: NSRect(x: 56, y: 56, width: 144, height: 144))
    outer.lineWidth = 14
    outer.stroke()
    let inner = NSBezierPath(ovalIn: NSRect(x: 94, y: 94, width: 68, height: 68))
    inner.lineWidth = 10
    inner.stroke()
    let dot = NSBezierPath(ovalIn: NSRect(x: 118, y: 118, width: 20, height: 20))
    dot.fill()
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
