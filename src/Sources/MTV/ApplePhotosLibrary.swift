import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import MTVCore
import Photos

/// Complete native PhotoKit bridge for macOS Apple Photos / iCloud Photos.
/// Supports Photos, Live Photos (PHLivePhoto), Videos (AVPlayerItem),
/// User Albums (including nested folders), iCloud Shared Albums, and Smart Albums.
/// Authorization is strictly lazy (never triggered at app launch).
actor ApplePhotosLibrary {
  static let shared = ApplePhotosLibrary()
  static let prefix = "apple-photos:"

  enum AssetKind: Equatable, Sendable {
    case photo(id: String)
    case livePhoto(id: String)
    case video(id: String, durationSeconds: Int)

    var localIdentifier: String {
      switch self {
      case .photo(let id), .livePhoto(let id), .video(let id, _): return id
      }
    }

    var isLivePhoto: Bool {
      if case .livePhoto = self { return true }
      return false
    }

    var isVideo: Bool {
      if case .video = self { return true }
      return false
    }

    var durationSeconds: Int? {
      if case .video(_, let d) = self { return d }
      return nil
    }

    static func parse(_ reference: String) -> AssetKind? {
      if reference.hasPrefix(ApplePhotosLibrary.prefix + "photo:") {
        let id = String(reference.dropFirst((ApplePhotosLibrary.prefix + "photo:").count))
        return id.isEmpty ? nil : .photo(id: id)
      }
      if reference.hasPrefix(ApplePhotosLibrary.prefix + "live:") {
        let id = String(reference.dropFirst((ApplePhotosLibrary.prefix + "live:").count))
        return id.isEmpty ? nil : .livePhoto(id: id)
      }
      if reference.hasPrefix(ApplePhotosLibrary.prefix + "video:") {
        let rest = String(reference.dropFirst((ApplePhotosLibrary.prefix + "video:").count))
        let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let dur = Int(parts[0]), !parts[1].isEmpty {
          return .video(id: parts[1], durationSeconds: max(0, dur))
        }
        return rest.isEmpty ? nil : .video(id: rest, durationSeconds: 0)
      }
      if reference.hasPrefix(ApplePhotosLibrary.prefix + "asset:") {
        let id = String(reference.dropFirst((ApplePhotosLibrary.prefix + "asset:").count))
        return id.isEmpty ? nil : .photo(id: id)
      }
      return nil
    }
  }

  struct AssetDetails: Sendable {
    let dateText: String
    let resolutionText: String
    let badgeText: String
    let isFavorite: Bool
    let duration: Double
  }

  private let pageSize = 60
  private let thumbGate = AsyncWorkGate(limit: 4)
  private let thumbCache = NSCache<NSString, NSData>()
  private var tokenToAssetID: [String: String] = [:]
  private var assetIDToToken: [String: String] = [:]
  private var folderCoverAssetID: [String: String] = [:]

  private static let smartAlbumCatalog: [(key: String, title: String, subtype: PHAssetCollectionSubtype)] = [
    ("depth", "人像", .smartAlbumDepthEffect),
    ("panoramas", "全景照片", .smartAlbumPanoramas),
    ("selfies", "自拍", .smartAlbumSelfPortraits),
    ("slomo", "慢动作", .smartAlbumSlomoVideos),
    ("timelapses", "延时摄影", .smartAlbumTimelapses),
    ("screenshots", "截屏", .smartAlbumScreenshots),
    ("animated", "动图", .smartAlbumAnimated),
    ("bursts", "连拍快照", .smartAlbumBursts),
    ("raw", "RAW 照片", .smartAlbumRAW),
    ("recently-added", "最近添加", .smartAlbumRecentlyAdded),
  ]

  private init() {
    thumbCache.totalCostLimit = 64_000_000
  }

  func release() {
    tokenToAssetID.removeAll()
    assetIDToToken.removeAll()
    folderCoverAssetID.removeAll()
    thumbCache.removeAllObjects()
  }

  // MARK: - Formatting Helpers

  nonisolated static func formatDuration(_ seconds: Int) -> String {
    let s = max(0, seconds)
    let h = s / 3600
    let m = (s % 3600) / 60
    let rem = s % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, rem) }
    return String(format: "%d:%02d", m, rem)
  }

  // MARK: - Authorization (Never Prompts at Runtime; Granted Only via SetupGuide or Plugin Install)

  private func isAuthorized() -> Bool {
    SystemPermissions.photosStatus() == .granted
  }

  // MARK: - Root & Collection Browsing

  func rootEntries() async -> [[String: Any]] {
    guard isAuthorized() else { return [] }
    let (entries, covers) = await Task.detached(priority: .userInitiated) { () -> ([[String: Any]], [String: String]) in
      var entries: [[String: Any]] = []
      var covers: [String: String] = [:]

      // 1. All Recent Photos, Live Photos & Videos
      let allOpts = Self.mediaFetchOptions()
      let allAssets = PHAsset.fetchAssets(with: allOpts)
      if allAssets.count > 0 {
        let ref = Self.prefix + "recents"
        if let first = allAssets.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-recents",
          "title": "最近项目",
          "subtitle": "\(allAssets.count) 项（照片 / 实况 / 视频）",
          "reference": ref,
          "kind": "folder",
          "overview": "按时间倒序浏览所有照片、实况照片与视频"
        ])
      }

      // 2. Favorites
      let favOpts = Self.mediaFetchOptions(extraPredicate: NSPredicate(format: "favorite == YES"))
      let favorites = PHAsset.fetchAssets(with: favOpts)
      if favorites.count > 0 {
        let ref = Self.prefix + "favorites"
        if let first = favorites.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-favorites",
          "title": "个人收藏",
          "subtitle": "\(favorites.count) 项",
          "reference": ref,
          "kind": "folder",
          "overview": "个人收藏的照片、实况与视频"
        ])
      }

      // 3. Live Photos
      let liveOpts = Self.mediaFetchOptions(
        extraPredicate: NSPredicate(
          format: "mediaType == %d AND (mediaSubtype & %d) != 0",
          PHAssetMediaType.image.rawValue,
          PHAssetMediaSubtype.photoLive.rawValue
        )
      )
      let livePhotos = PHAsset.fetchAssets(with: liveOpts)
      if livePhotos.count > 0 {
        let ref = Self.prefix + "live-photos"
        if let first = livePhotos.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-live",
          "title": "实况照片",
          "subtitle": "\(livePhotos.count) 张实况",
          "reference": ref,
          "kind": "folder",
          "overview": "支持有声动态回放的 Live Photo"
        ])
      }

      // 4. Videos
      let videoOpts = Self.mediaFetchOptions(
        extraPredicate: NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
      )
      let videos = PHAsset.fetchAssets(with: videoOpts)
      if videos.count > 0 {
        let ref = Self.prefix + "videos"
        if let first = videos.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-videos",
          "title": "视频",
          "subtitle": "\(videos.count) 个视频",
          "reference": ref,
          "kind": "folder",
          "overview": "普通视频、慢动作与延时摄影"
        ])
      }

      // 5. User Albums (regular + nested in folders + synced/imported)
      let (userAlbumItems, userCovers) = Self.listUserAlbums()
      if !userAlbumItems.isEmpty {
        let ref = Self.prefix + "albums"
        if let cover = userAlbumItems.compactMap({ ($0["reference"] as? String).flatMap { userCovers[$0] } }).first {
          covers[ref] = cover
        }
        entries.append([
          "id": "apple-photos-albums",
          "title": "我的相簿",
          "subtitle": "\(userAlbumItems.count) 个相簿",
          "reference": ref,
          "kind": "folder",
          "overview": "自定义相簿与文件夹内相簿"
        ])
      }

      // 6. iCloud Shared Albums
      let (sharedItems, sharedCovers) = Self.listSharedAlbums()
      if !sharedItems.isEmpty {
        let ref = Self.prefix + "shared-albums"
        if let cover = sharedItems.compactMap({ ($0["reference"] as? String).flatMap { sharedCovers[$0] } }).first {
          covers[ref] = cover
        }
        entries.append([
          "id": "apple-photos-shared",
          "title": "共享相簿",
          "subtitle": "\(sharedItems.count) 个共享相簿",
          "reference": ref,
          "kind": "folder",
          "overview": "iCloud 共享相簿"
        ])
      }

      // 7. Smart Albums / Media Types (Portraits, Panoramas, Slow-mo, Screenshots, etc.)
      let (smartItems, smartCovers) = Self.listSmartAlbums()
      if !smartItems.isEmpty {
        let ref = Self.prefix + "smart-albums"
        if let firstRef = smartItems.first?["reference"] as? String, let cover = smartCovers[firstRef] {
          covers[ref] = cover
        }
        entries.append([
          "id": "apple-photos-smart",
          "title": "媒体类型",
          "subtitle": "\(smartItems.count) 个智能分类",
          "reference": ref,
          "kind": "folder",
          "overview": "人像、全景、自拍、慢动作、延时摄影、截屏等"
        ])
      }

      return (entries, covers)
    }.value

    for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
    return entries
  }

  func browse(input: [String: String]) async throws -> Data {
    guard isAuthorized() else {
      throw MTVError.message("照片图库尚未授权。请前往「设置 → 使用引导」一次性完成权限配置，日常浏览不会重复弹窗。")
    }
    let reference = input["reference"] ?? ""
    let query = (input["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let pageIndex = max(0, Int(input["page"] ?? "0") ?? 0)
    let limit = pageSize

    if !query.isEmpty {
      let (items, covers, nextPage) = await Task.detached(priority: .userInitiated) {
        Self.searchLibrary(query: query, page: pageIndex, pageSize: limit)
      }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      var payload: [String: Any] = ["items": items]
      if let nextPage { payload["next"] = nextPage }
      return try JSONSerialization.data(withJSONObject: payload)
    }

    if reference == Self.prefix + "albums" {
      let (items, covers) = await Task.detached(priority: .userInitiated) { Self.listUserAlbums() }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    if reference == Self.prefix + "shared-albums" {
      let (items, covers) = await Task.detached(priority: .userInitiated) { Self.listSharedAlbums() }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    if reference == Self.prefix + "smart-albums" {
      let (items, covers) = await Task.detached(priority: .userInitiated) { Self.listSmartAlbums() }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    let (items, nextPage) = await Task.detached(priority: .userInitiated) {
      Self.fetchAssetsPage(reference: reference, page: pageIndex, pageSize: limit)
    }.value
    var payload: [String: Any] = ["items": items]
    if let nextPage { payload["next"] = nextPage }
    return try JSONSerialization.data(withJSONObject: payload)
  }

  // MARK: - Artwork, Full-Res Photo, Live Photo & Video Access

  func artworkURL(for reference: String) -> String? {
    let assetID: String
    if let parsed = AssetKind.parse(reference) {
      assetID = parsed.localIdentifier
    } else if let cover = folderCoverAssetID[reference] {
      assetID = cover
    } else {
      return nil
    }
    guard !assetID.isEmpty else { return nil }
    let token = assetIDToToken[assetID] ?? UUID().uuidString.lowercased()
    assetIDToToken[assetID] = token
    tokenToAssetID[token] = assetID
    return "mactv-photo-asset://" + token
  }

  func thumbnail(_ url: URL) async throws -> Data {
    guard url.scheme == "mactv-photo-asset", let token = url.host, let assetID = tokenToAssetID[token] else {
      throw MTVError.message("Unknown Apple Photos artwork")
    }
    let cacheKey = assetID as NSString
    if let cached = thumbCache.object(forKey: cacheKey) { return cached as Data }
    let data = try await thumbGate.run {
      try await Self.requestThumbnailData(localIdentifier: assetID)
    }
    thumbCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
    return data
  }

  func read(reference: String, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
    guard let parsed = AssetKind.parse(reference) else {
      throw MTVError.message("Invalid Apple Photos asset reference")
    }
    return try await Self.requestFullImageData(localIdentifier: parsed.localIdentifier, progress: progress)
  }

  func requestLivePhoto(
    reference: String,
    targetSize: CGSize = CGSize(width: 2560, height: 2560),
    progress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> PHLivePhoto {
    guard let parsed = AssetKind.parse(reference) else {
      throw MTVError.message("Invalid Live Photo reference")
    }
    return try await Self.fetchLivePhoto(localIdentifier: parsed.localIdentifier, targetSize: targetSize, progress: progress)
  }

  func requestVideoPlayerItem(
    reference: String,
    progress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> AVPlayerItem {
    guard let parsed = AssetKind.parse(reference) else {
      throw MTVError.message("Invalid Apple Photos video reference")
    }
    return try await Self.fetchVideoPlayerItem(localIdentifier: parsed.localIdentifier, progress: progress)
  }

  func assetDetails(reference: String) async -> AssetDetails? {
    guard let parsed = AssetKind.parse(reference) else { return nil }
    return await Task.detached(priority: .utility) {
      let result = PHAsset.fetchAssets(withLocalIdentifiers: [parsed.localIdentifier], options: nil)
      guard let asset = result.firstObject else { return nil }
      let formatter = DateFormatter()
      formatter.dateFormat = "yyyy年M月d日 HH:mm"
      let dateText = asset.creationDate.map { formatter.string(from: $0) } ?? ""
      let resText = asset.pixelWidth > 0 && asset.pixelHeight > 0 ? "\(asset.pixelWidth) × \(asset.pixelHeight)" : ""
      let badge: String
      if asset.mediaType == .video {
        if asset.mediaSubtypes.contains(.videoHighFrameRate) { badge = "慢动作" }
        else if asset.mediaSubtypes.contains(.videoTimelapse) { badge = "延时摄影" }
        else { badge = "视频" }
      } else if asset.mediaSubtypes.contains(.photoLive) {
        badge = "实况照片"
      } else if asset.mediaSubtypes.contains(.photoDepthEffect) {
        badge = "人像"
      } else if asset.mediaSubtypes.contains(.photoPanorama) {
        badge = "全景"
      } else {
        badge = "照片"
      }
      return AssetDetails(
        dateText: dateText,
        resolutionText: resText,
        badgeText: badge,
        isFavorite: asset.isFavorite,
        duration: asset.duration
      )
    }.value
  }

  // MARK: - PhotoKit Fetch Helpers (Nonisolated)

  private nonisolated static func mediaFetchOptions(extraPredicate: NSPredicate? = nil) -> PHFetchOptions {
    let options = PHFetchOptions()
    let base = NSPredicate(
      format: "mediaType == %d OR mediaType == %d",
      PHAssetMediaType.image.rawValue,
      PHAssetMediaType.video.rawValue
    )
    if let extraPredicate {
      options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [base, extraPredicate])
    } else {
      options.predicate = base
    }
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    return options
  }

  private nonisolated static func collectUserAlbums(from list: PHFetchResult<PHCollection>, into out: inout [PHAssetCollection], seen: inout Set<String>) {
    for idx in 0..<list.count {
      let collection = list.object(at: idx)
      if let album = collection as? PHAssetCollection {
        guard album.assetCollectionSubtype != .albumCloudShared else { continue }
        if seen.insert(album.localIdentifier).inserted { out.append(album) }
      } else if let folder = collection as? PHCollectionList {
        let nested = PHCollection.fetchCollections(in: folder, options: nil)
        collectUserAlbums(from: nested, into: &out, seen: &seen)
      }
    }
  }

  private nonisolated static func listUserAlbums() -> ([[String: Any]], [String: String]) {
    var collections: [PHAssetCollection] = []
    var seen = Set<String>()

    // 1. Top-level user collections (includes albums & nested folders)
    let topLevel = PHCollectionList.fetchTopLevelUserCollections(with: nil)
    collectUserAlbums(from: topLevel, into: &collections, seen: &seen)

    // 2. Also include any regular / synced / imported albums not surfaced at top level
    for subtype: PHAssetCollectionSubtype in [.albumRegular, .albumSyncedAlbum, .albumImported] {
      let fetched = PHAssetCollection.fetchAssetCollections(with: .album, subtype: subtype, options: nil)
      fetched.enumerateObjects { album, _, _ in
        if seen.insert(album.localIdentifier).inserted { collections.append(album) }
      }
    }

    return buildAlbumEntries(collections, includeEmpty: false)
  }

  private nonisolated static func listSharedAlbums() -> ([[String: Any]], [String: String]) {
    var collections: [PHAssetCollection] = []
    let shared = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumCloudShared, options: nil)
    shared.enumerateObjects { album, _, _ in collections.append(album) }
    return buildAlbumEntries(collections, includeEmpty: true)
  }

  private nonisolated static func listSmartAlbums() -> ([[String: Any]], [String: String]) {
    let mediaOpts = mediaFetchOptions()
    var items: [[String: Any]] = []
    var covers: [String: String] = [:]

    for entry in smartAlbumCatalog {
      let fetched = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: entry.subtype, options: nil)
      guard let collection = fetched.firstObject else { continue }
      let assets = PHAsset.fetchAssets(in: collection, options: mediaOpts)
      guard assets.count > 0 else { continue }
      let ref = Self.prefix + "smart:" + entry.key
      if let cover = assets.firstObject?.localIdentifier { covers[ref] = cover }
      items.append([
        "id": Self.stableID(ref),
        "title": entry.title,
        "subtitle": Self.countSubtitle(assets),
        "reference": ref,
        "kind": "folder",
        "overview": ""
      ])
    }
    return (items, covers)
  }

  private nonisolated static func buildAlbumEntries(
    _ collections: [PHAssetCollection],
    includeEmpty: Bool
  ) -> ([[String: Any]], [String: String]) {
    let mediaOpts = mediaFetchOptions()
    var items: [[String: Any]] = []
    var covers: [String: String] = [:]

    for collection in collections {
      guard items.count < 180 else { break }
      let assets = PHAsset.fetchAssets(in: collection, options: mediaOpts)
      if !includeEmpty && assets.count == 0 { continue }
      let rawTitle = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let title = rawTitle.isEmpty ? "未命名相簿" : rawTitle
      let ref = Self.prefix + "album:" + collection.localIdentifier
      if let cover = assets.firstObject?.localIdentifier {
        covers[ref] = cover
      }
      items.append([
        "id": Self.stableID(ref),
        "title": title,
        "subtitle": assets.count == 0 ? "暂无项目" : Self.countSubtitle(assets),
        "reference": ref,
        "kind": "folder",
        "overview": ""
      ])
    }
    items.sort {
      ($0["title"] as? String ?? "").localizedStandardCompare($1["title"] as? String ?? "") == .orderedAscending
    }
    return (items, covers)
  }

  private nonisolated static func countSubtitle(_ assets: PHFetchResult<PHAsset>) -> String {
    let photos = assets.countOfAssets(with: .image)
    let videos = assets.countOfAssets(with: .video)
    if photos > 0 && videos > 0 { return "\(photos) 张照片 · \(videos) 个视频" }
    if videos > 0 { return "\(videos) 个视频" }
    return "\(photos) 张照片"
  }

  private nonisolated static func searchLibrary(query: String, page: Int, pageSize: Int) -> ([[String: Any]], [String: String], String?) {
    // Support 4-digit year search (e.g., "2025") to browse assets from that year directly
    if query.count == 4, let year = Int(query), (1990...2099).contains(year) {
      var startComp = DateComponents(); startComp.year = year; startComp.month = 1; startComp.day = 1
      var endComp = DateComponents(); endComp.year = year + 1; endComp.month = 1; endComp.day = 1
      if let start = Calendar.current.date(from: startComp), let end = Calendar.current.date(from: endComp) {
        let opts = mediaFetchOptions(extraPredicate: NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate))
        let fetched = PHAsset.fetchAssets(with: opts)
        let (items, next) = paginate(fetched: fetched, page: page, pageSize: pageSize)
        return (items, [:], next)
      }
    }

    let (userAlbums, userCovers) = listUserAlbums()
    let (sharedAlbums, sharedCovers) = listSharedAlbums()
    let (smartAlbums, smartCovers) = listSmartAlbums()
    let allAlbums = userAlbums + sharedAlbums + smartAlbums
    var mergedCovers = userCovers
    for (k, v) in sharedCovers { mergedCovers[k] = v }
    for (k, v) in smartCovers { mergedCovers[k] = v }

    let matched = allAlbums.filter {
      ($0["title"] as? String ?? "").localizedCaseInsensitiveContains(query)
    }
    return (matched, mergedCovers, nil)
  }

  private nonisolated static func fetchAssetsPage(reference: String, page: Int, pageSize: Int) -> ([[String: Any]], String?) {
    let fetched: PHFetchResult<PHAsset>
    if reference == Self.prefix + "recents" {
      fetched = PHAsset.fetchAssets(with: mediaFetchOptions())
    } else if reference == Self.prefix + "favorites" {
      fetched = PHAsset.fetchAssets(with: mediaFetchOptions(extraPredicate: NSPredicate(format: "favorite == YES")))
    } else if reference == Self.prefix + "live-photos" {
      let pred = NSPredicate(
        format: "mediaType == %d AND (mediaSubtype & %d) != 0",
        PHAssetMediaType.image.rawValue,
        PHAssetMediaSubtype.photoLive.rawValue
      )
      fetched = PHAsset.fetchAssets(with: mediaFetchOptions(extraPredicate: pred))
    } else if reference == Self.prefix + "videos" {
      let pred = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
      fetched = PHAsset.fetchAssets(with: mediaFetchOptions(extraPredicate: pred))
    } else if reference.hasPrefix(Self.prefix + "smart:") {
      let key = String(reference.dropFirst((Self.prefix + "smart:").count))
      guard let entry = smartAlbumCatalog.first(where: { $0.key == key }),
            let collection = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: entry.subtype, options: nil).firstObject else {
        return ([], nil)
      }
      fetched = PHAsset.fetchAssets(in: collection, options: mediaFetchOptions())
    } else if reference.hasPrefix(Self.prefix + "album:") {
      let albumID = String(reference.dropFirst((Self.prefix + "album:").count))
      let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil)
      guard let collection = collections.firstObject else { return ([], nil) }
      fetched = PHAsset.fetchAssets(in: collection, options: mediaFetchOptions())
    } else {
      return ([], nil)
    }

    return paginate(fetched: fetched, page: page, pageSize: pageSize)
  }

  private nonisolated static func paginate(fetched: PHFetchResult<PHAsset>, page: Int, pageSize: Int) -> ([[String: Any]], String?) {
    let total = fetched.count
    let start = page * pageSize
    guard start < total else { return ([], nil) }
    let end = min(total, start + pageSize)

    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm"

    var items: [[String: Any]] = []
    items.reserveCapacity(end - start)
    for index in start..<end {
      let asset = fetched.object(at: index)
      let dateText = asset.creationDate.map { formatter.string(from: $0) } ?? "照片"
      let ref: String
      let subtitle: String
      if asset.mediaType == .video {
        let dur = max(0, Int(round(asset.duration)))
        ref = Self.prefix + "video:\(dur):" + asset.localIdentifier
        let kindLabel = asset.mediaSubtypes.contains(.videoHighFrameRate) ? "慢动作"
          : asset.mediaSubtypes.contains(.videoTimelapse) ? "延时摄影" : "视频"
        subtitle = "\(kindLabel) \(Self.formatDuration(dur))"
      } else if asset.mediaSubtypes.contains(.photoLive) {
        ref = Self.prefix + "live:" + asset.localIdentifier
        subtitle = "实况 · \(asset.pixelWidth) × \(asset.pixelHeight)"
      } else {
        ref = Self.prefix + "photo:" + asset.localIdentifier
        subtitle = "\(asset.pixelWidth) × \(asset.pixelHeight)"
      }
      // Always kind: "photo" so community.gallery plugin contract remains 100% compatible;
      // actual media subtype (still / live / video + duration) is encoded in `reference`.
      items.append([
        "id": Self.stableID(ref),
        "title": dateText,
        "subtitle": subtitle,
        "reference": ref,
        "kind": "photo",
        "overview": ""
      ])
    }
    let next = end < total ? String(page + 1) : nil
    return (items, next)
  }

  // MARK: - Media Decoding & iCloud Requests

  private nonisolated static func requestThumbnailData(localIdentifier: String) async throws -> Data {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = assets.firstObject else { throw MTVError.message("找不到照片") }
    return try await withCheckedThrowingContinuation { continuation in
      let options = PHImageRequestOptions()
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.resizeMode = .fast
      options.isSynchronous = false
      var resumed = false
      PHImageManager.default().requestImage(
        for: asset,
        targetSize: CGSize(width: 720, height: 720),
        contentMode: .aspectFill,
        options: options
      ) { image, info in
        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
        if degraded { return }
        guard !resumed else { return }
        resumed = true
        if let image,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84])
        {
          continuation.resume(returning: jpeg)
        } else {
          continuation.resume(throwing: MTVError.message("无法生成照片缩略图"))
        }
      }
    }
  }

  private nonisolated static func requestFullImageData(
    localIdentifier: String,
    progress: (@Sendable (Double) -> Void)?
  ) async throws -> Data {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = assets.firstObject else { throw MTVError.message("找不到照片") }
    return try await withCheckedThrowingContinuation { continuation in
      let options = PHImageRequestOptions()
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.version = .current
      options.isSynchronous = false
      if let progress {
        options.progressHandler = { value, _, _, _ in progress(value) }
      }
      var resumed = false
      PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
        guard !resumed else { return }
        resumed = true
        if let data, !data.isEmpty {
          continuation.resume(returning: data)
        } else if let error = info?[PHImageErrorKey] as? Error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(throwing: MTVError.message("无法读取原图"))
        }
      }
    }
  }

  private nonisolated static func fetchLivePhoto(
    localIdentifier: String,
    targetSize: CGSize,
    progress: (@Sendable (Double) -> Void)?
  ) async throws -> PHLivePhoto {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = assets.firstObject else { throw MTVError.message("找不到实况照片") }
    return try await withCheckedThrowingContinuation { continuation in
      let options = PHLivePhotoRequestOptions()
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.version = .current
      if let progress {
        options.progressHandler = { value, _, _, _ in progress(value) }
      }
      var resumed = false
      PHImageManager.default().requestLivePhoto(
        for: asset,
        targetSize: targetSize,
        contentMode: .aspectFit,
        options: options
      ) { livePhoto, info in
        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
        if degraded { return }
        guard !resumed else { return }
        resumed = true
        if let livePhoto {
          continuation.resume(returning: livePhoto)
        } else if let error = info?[PHImageErrorKey] as? Error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(throwing: MTVError.message("无法加载实况照片"))
        }
      }
    }
  }

  private nonisolated static func fetchVideoPlayerItem(
    localIdentifier: String,
    progress: (@Sendable (Double) -> Void)?
  ) async throws -> AVPlayerItem {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = assets.firstObject else { throw MTVError.message("找不到视频") }
    return try await withCheckedThrowingContinuation { continuation in
      let options = PHVideoRequestOptions()
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.version = .current
      if let progress {
        options.progressHandler = { value, _, _, _ in progress(value) }
      }
      var resumed = false
      PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
        guard !resumed else { return }
        resumed = true
        if let playerItem {
          continuation.resume(returning: playerItem)
        } else if let error = info?[PHImageErrorKey] as? Error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(throwing: MTVError.message("无法加载视频"))
        }
      }
    }
  }

  private nonisolated static func stableID(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }
}
