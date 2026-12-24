import Foundation

public enum LibraryBrowseKind: String, CaseIterable, Sendable {
  case all, movies, series, extras
  public var title: String {
    switch self {
    case .all: return L("全部")
    case .movies: return L("电影")
    case .series: return L("剧集")
    case .extras: return L("附加内容")
    }
  }
}

public enum LibraryBrowseOrder: String, CaseIterable, Sendable {
  case lastWatched = "lastWatched"
  case addedDate = "newestAdded"
  case year = "newestYear"
  case title = "title"

  public var title: String {
    switch self {
    case .lastWatched: return L("最近观看")
    case .addedDate: return L("添加日期")
    case .year: return L("年份")
    case .title: return L("标题")
    }
  }
}

public struct LibraryBrowseOptions: Equatable, Sendable {
  public var kind: LibraryBrowseKind
  public var order: LibraryBrowseOrder
  public var reversed: Bool

  public init(kind: LibraryBrowseKind = .all, order: LibraryBrowseOrder = .title, reversed: Bool = false) {
    self.kind = kind
    self.order = order
    self.reversed = reversed
  }

  public static func restored(kindRaw: String?, orderRaw: String?, reversed: Bool) -> Self {
    let kind = kindRaw.flatMap(LibraryBrowseKind.init(rawValue:)) ?? .all
    if orderRaw == "reverseTitle" {
      return Self(kind: kind, order: .title, reversed: true)
    }
    let order = orderRaw.flatMap(LibraryBrowseOrder.init(rawValue:)) ?? .title
    return Self(kind: kind, order: order, reversed: reversed)
  }

  public var orderSummary: String {
    reversed ? "\(order.title) · \(L("逆序"))" : order.title
  }

  public func apply(_ items: [MediaItem], query: String = "", sourceTitle: String = "", lastWatched: (MediaItem) -> Date? = { _ in nil }) -> [MediaItem] {
    let search = LibrarySearch(query)
    return items.filter { item in
      guard item.source == "local", !item.isFolder else { return false }
      let television = item.kind == .series || item.kind == .season || item.localMetadata?.episode != nil
      let isExtras = item.kind == .extras
      switch kind {
      case .all:
        guard !isExtras else { return false }
      case .movies:
        guard !television && !isExtras else { return false }
      case .series:
        guard television && !isExtras else { return false }
      case .extras:
        guard isExtras else { return false }
      }
      return search.matches(item, sourceTitle: sourceTitle)
    }.sorted { a, b in
      switch order {
      case .lastWatched:
        let left = lastWatched(a), right = lastWatched(b)
        if left != right {
          if let left, let right { return reversed ? left < right : left > right }
          return left != nil
        }
      case .addedDate:
        if a.addedAt != b.addedAt {
          if let left = a.addedAt, let right = b.addedAt { return reversed ? left < right : left > right }
          return a.addedAt != nil
        }
      case .year:
        let left = a.localMetadata?.year, right = b.localMetadata?.year
        if left != right {
          if let left, let right { return reversed ? left < right : left > right }
          return left != nil
        }
      case .title:
        break
      }
      let title = a.title.localizedStandardCompare(b.title)
      if title != .orderedSame {
        return (order == .title && reversed) ? title == .orderedDescending : title == .orderedAscending
      }
      return a.id.localizedStandardCompare(b.id) == .orderedAscending
    }
  }
}
