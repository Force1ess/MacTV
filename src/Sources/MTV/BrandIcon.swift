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
