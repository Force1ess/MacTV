import Foundation

public struct QuarkPinnedFolder: Codable, Hashable, Identifiable, Sendable {
  public let reference: String
  public let title: String
  public var id: String { reference }

  public init(reference: String, title: String) {
    self.reference = reference
    self.title = title
  }
}

public struct QuarkPinnedFoldersStore {
  public static let defaultsKey = "mtv.quark.pinnedFolders.v1"
  public static let maxPinned = 24

  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func load() -> [QuarkPinnedFolder] {
    guard let data = defaults.data(forKey: Self.defaultsKey),
      let list = try? JSONDecoder().decode([QuarkPinnedFolder].self, from: data)
    else { return [] }
    return list.filter { !$0.reference.isEmpty && !$0.title.isEmpty }
  }

  private func save(_ list: [QuarkPinnedFolder]) {
    if let data = try? JSONEncoder().encode(Array(list.prefix(Self.maxPinned))) {
      defaults.set(data, forKey: Self.defaultsKey)
    }
  }

  public func isPinned(reference: String) -> Bool {
    load().contains { $0.reference == reference }
  }

  @discardableResult
  public func toggle(reference: String, title: String) -> Bool {
    let cleanRef = reference.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanRef.isEmpty, !cleanTitle.isEmpty else { return false }
    var list = load()
    if let index = list.firstIndex(where: { $0.reference == cleanRef }) {
      list.remove(at: index)
      save(list)
      return false
    } else {
      list.insert(QuarkPinnedFolder(reference: cleanRef, title: cleanTitle), at: 0)
      save(list)
      return true
    }
  }

  public func remove(reference: String) {
    var list = load()
    list.removeAll { $0.reference == reference }
    save(list)
  }

  public func mergeIntoRoot(_ items: [MediaItem]) -> [MediaItem] {
    let pinned = load()
    guard !pinned.isEmpty else { return items }
    let pinnedRefs = Set(pinned.map(\.reference))
    let pinnedItems = pinned.map { folder in
      MediaItem(
        id: "quark-pin:" + folder.reference,
        title: folder.title,
        subtitle: "已置顶",
        source: "mtv.quark",
        reference: folder.reference,
        kind: .folder
      )
    }
    let remaining = items.filter { item in
      guard item.isFolder, let ref = item.reference else { return true }
      return !pinnedRefs.contains(ref)
    }
    return pinnedItems + remaining
  }
}
