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
    let targetBundleID: String?
    if let launchID = plugin.manifest.applicationLaunch?.bundleID, !launchID.isEmpty {
      targetBundleID = launchID
    } else if plugin.id == "mtv.macnativegames" {
      targetBundleID = MacNativeGamesCatalog.launcherBundleID
    } else {
      targetBundleID = nil
    }
    guard let bundleID = targetBundleID else { return nil }
    if let cached = appIconCache[bundleID] { return cached }
    if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      let icon = NSWorkspace.shared.icon(forFile: appURL.path)
      appIconCache[bundleID] = icon
      return icon
    }
    if plugin.id == "mtv.macnativegames", let launcherURL = MacNativeGamesCatalog.discoverLauncherApp() {
      let icon = NSWorkspace.shared.icon(forFile: launcherURL.path)
      appIconCache[bundleID] = icon
      return icon
    }
    return nil
  }
}
