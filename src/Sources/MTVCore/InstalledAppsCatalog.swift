import Foundation

public struct InstalledMacApp: Identifiable, Hashable, Codable, Sendable {
  public let id: String
  public let name: String
  public let bundleID: String
  public let path: String
  public let category: String
  public let isSystemApp: Bool

  public init(
    id: String, name: String, bundleID: String, path: String,
    category: String = "", isSystemApp: Bool = false
  ) {
    self.id = id
    self.name = name
    self.bundleID = bundleID
    self.path = path
    self.category = category
    self.isSystemApp = isSystemApp
  }
}

public enum InstalledAppsCatalog {
  public static let excludedBundleIDs: Set<String> = [
    "local.mtv.preview",
    "local.mtv.plugin-host",
    "local.mtv.music-library",
    "com.mactv.app"
  ]

  public static func defaultDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [(url: URL, isSystem: Bool)] {
    [
      (URL(fileURLWithPath: "/Applications", isDirectory: true), false),
      (home.appendingPathComponent("Applications", isDirectory: true), false),
      (URL(fileURLWithPath: "/System/Applications", isDirectory: true), true)
    ]
  }

  public static func discover(
    directories: [(url: URL, isSystem: Bool)]? = nil,
    includeSystemApps: Bool = true
  ) -> [InstalledMacApp] {
    let fm = FileManager.default
    let roots = directories ?? defaultDirectories(home: fm.homeDirectoryForCurrentUser)
    var seenPaths = Set<String>()
    var seenBundleIDs = Set<String>()
    var results: [InstalledMacApp] = []

    for (dir, isSystem) in roots {
      if isSystem && !includeSystemApps { continue }
      guard let entries = try? fm.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
      ) else { continue }
      for entry in entries where entry.pathExtension.lowercased() == "app" {
        let canonical = entry.resolvingSymlinksInPath().standardizedFileURL
        guard seenPaths.insert(canonical.path).inserted else { continue }
        guard let app = inspect(at: entry, canonicalURL: canonical, isSystem: isSystem) else { continue }
        if !app.bundleID.isEmpty, excludedBundleIDs.contains(app.bundleID) { continue }
        if app.name == "MacTV" { continue }
        if !app.bundleID.isEmpty, !seenBundleIDs.insert(app.bundleID).inserted { continue }
        results.append(app)
      }
    }

    return results.sorted { lhs, rhs in
      if lhs.isSystemApp != rhs.isSystemApp { return !lhs.isSystemApp }
      let cmp = lhs.name.localizedStandardCompare(rhs.name)
      return cmp == .orderedSame ? lhs.path < rhs.path : cmp == .orderedAscending
    }
  }

  public static func inspect(at url: URL, canonicalURL: URL? = nil, isSystem: Bool = false) -> InstalledMacApp? {
    let fm = FileManager.default
    let target = canonicalURL ?? url.resolvingSymlinksInPath().standardizedFileURL
    let plistURL = target.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    // Skip background-only daemons and helper UI agents
    if plist["LSBackgroundOnly"] as? Bool == true || plist["LSUIElement"] as? Bool == true {
      return nil
    }
    let bundleID = (plist["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let rawName = fm.displayName(atPath: url.path)
      .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards, .caseInsensitive])
    let plistName = (plist["CFBundleDisplayName"] as? String)
      ?? (plist["CFBundleName"] as? String)
      ?? url.deletingPathExtension().lastPathComponent
    let name = rawName.isEmpty ? plistName : rawName
    let category = localizedCategory(plist["LSApplicationCategoryType"] as? String)
    return InstalledMacApp(
      id: bundleID.isEmpty ? target.path : bundleID,
      name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      bundleID: bundleID,
      path: url.path,
      category: category,
      isSystemApp: isSystem
    )
  }

  public static func localizedCategory(_ raw: String?) -> String {
    guard let raw = raw?.lowercased(), !raw.isEmpty else { return "" }
    if raw.contains("games") { return "游戏" }
    if raw.contains("video") || raw.contains("entertainment") || raw.contains("music") { return "影音" }
    if raw.contains("developer") { return "开发" }
    if raw.contains("productivity") || raw.contains("utilities") { return "工具" }
    return ""
  }
}
