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

  static func image(_ pluginID: String) -> NSImage? { bundledImages[pluginID] }

  static func image(for plugin: PluginRecord) -> NSImage? {
    if let bundled = bundledImages[plugin.id] { return bundled }
    guard let bundleID = plugin.manifest.applicationLaunch?.bundleID, !bundleID.isEmpty else { return nil }
    if let cached = appIconCache[bundleID] { return cached }
    guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: appURL.path)
    appIconCache[bundleID] = icon
    return icon
  }
}
