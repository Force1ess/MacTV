import AppKit
import CryptoKit
import Foundation
import ImageIO
import MTVCore
import Photos

/// Native PhotoKit bridge for macOS Apple Photos / iCloud Photos.
/// Authorization is strictly lazy (never triggered at app launch).
actor ApplePhotosLibrary {
  static let shared = ApplePhotosLibrary()
  static let prefix = "apple-photos:"

  private let pageSize = 60
  private let thumbGate = AsyncWorkGate(limit: 4)
  private let thumbCache = NSCache<NSString, NSData>()
  private var tokenToAssetID: [String: String] = [:]
  private var assetIDToToken: [String: String] = [:]
  private var folderCoverAssetID: [String: String] = [:]

  private init() {
    thumbCache.totalCostLimit = 48_000_000
  }

  func release() {
    tokenToAssetID.removeAll()
    assetIDToToken.removeAll()
    folderCoverAssetID.removeAll()
    thumbCache.removeAllObjects()
  }

  // MARK: - Authorization (Strictly On-Demand)

  private func ensureAuthorized() async -> PHAuthorizationStatus {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if status == .notDetermined {
      return await withCheckedContinuation { cont in
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { result in
          cont.resume(returning: result)
        }
      }
    }
    return status
  }

  // MARK: - Root & Collection Browsing

  func rootEntries() async -> [[String: Any]] {
    let status = await ensureAuthorized()
    guard status == .authorized || status == .limited else {
      return []
    }
    let (entries, covers) = await Task.detached(priority: .userInitiated) { () -> ([[String: Any]], [String: String]) in
      let imageOptions = PHFetchOptions()
      imageOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
      imageOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

      var entries: [[String: Any]] = []
      var covers: [String: String] = [:]

      let allImages = PHAsset.fetchAssets(with: imageOptions)
      if allImages.count > 0 {
        let ref = Self.prefix + "recents"
        if let first = allImages.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-recents",
          "title": "照片 · 最近项目",
          "subtitle": "\(allImages.count) 张照片",
          "reference": ref,
          "kind": "folder",
          "overview": "Apple 照片图库中的最新照片"
        ])
      }

      let favOptions = PHFetchOptions()
      favOptions.predicate = NSPredicate(
        format: "mediaType == %d AND favorite == YES",
        PHAssetMediaType.image.rawValue
      )
      favOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      let favorites = PHAsset.fetchAssets(with: favOptions)
      if favorites.count > 0 {
        let ref = Self.prefix + "favorites"
        if let first = favorites.firstObject { covers[ref] = first.localIdentifier }
        entries.append([
          "id": "apple-photos-favorites",
          "title": "个人收藏",
          "subtitle": "\(favorites.count) 张照片",
          "reference": ref,
          "kind": "folder",
          "overview": "Apple 照片中的个人收藏"
        ])
      }

      let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
      var albumCount = 0
      var firstAlbumCover: String?
      userAlbums.enumerateObjects { collection, _, _ in
        let assets = PHAsset.fetchAssets(in: collection, options: imageOptions)
        if assets.count > 0 {
          albumCount += 1
          if firstAlbumCover == nil { firstAlbumCover = assets.firstObject?.localIdentifier }
        }
      }
      if albumCount > 0 {
        let ref = Self.prefix + "albums"
        if let cover = firstAlbumCover { covers[ref] = cover }
        entries.append([
          "id": "apple-photos-albums",
          "title": "照片相簿",
          "subtitle": "\(albumCount) 个相簿",
          "reference": ref,
          "kind": "folder",
          "overview": "浏览 Apple 照片中的自定义相簿"
        ])
      }

      return (entries, covers)
    }.value
    for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
    return entries
  }

  func browse(input: [String: String]) async throws -> Data {
    let status = await ensureAuthorized()
    guard status == .authorized || status == .limited else {
      throw MTVError.message("未获得 Apple 照片权限。请在「系统设置 → 隐私与安全性 → 照片」中允许 MacTV 访问图库。")
    }
    let reference = input["reference"] ?? ""
    let query = (input["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let pageIndex = max(0, Int(input["page"] ?? "0") ?? 0)
    let limit = pageSize

    if !query.isEmpty {
      let (items, covers) = await Task.detached(priority: .userInitiated) {
        Self.searchAlbums(query: query)
      }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    if reference == Self.prefix + "albums" {
      let (items, covers) = await Task.detached(priority: .userInitiated) {
        Self.listAlbums()
      }.value
      for (ref, assetID) in covers { folderCoverAssetID[ref] = assetID }
      return try JSONSerialization.data(withJSONObject: ["items": items])
    }

    let (items, nextPage) = await Task.detached(priority: .userInitiated) {
      Self.fetchPhotosPage(reference: reference, page: pageIndex, pageSize: limit)
    }.value
    var payload: [String: Any] = ["items": items]
    if let nextPage { payload["next"] = nextPage }
    return try JSONSerialization.data(withJSONObject: payload)
  }

  // MARK: - Artwork & Full-Resolution Reading

  func artworkURL(for reference: String) -> String? {
    let assetID: String
    if reference.hasPrefix(Self.prefix + "asset:") {
      assetID = String(reference.dropFirst((Self.prefix + "asset:").count))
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
    if let cached = thumbCache.object(forKey: cacheKey) {
      return cached as Data
    }
    let data = try await thumbGate.run {
      try await Self.requestThumbnailData(localIdentifier: assetID)
    }
    thumbCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
    return data
  }

  func read(reference: String) async throws -> Data {
    let assetPrefix = Self.prefix + "asset:"
    guard reference.hasPrefix(assetPrefix) else {
      throw MTVError.message("Invalid Apple Photos asset reference")
    }
    let assetID = String(reference.dropFirst(assetPrefix.count))
    return try await Self.requestFullImageData(localIdentifier: assetID)
  }

  // MARK: - PhotoKit Fetch Helpers (Nonisolated)

  private nonisolated static func listAlbums() -> ([[String: Any]], [String: String]) {
    let imageOptions = PHFetchOptions()
    imageOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
    imageOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

    let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
    var items: [[String: Any]] = []
    var covers: [String: String] = [:]
    albums.enumerateObjects { collection, _, _ in
      guard items.count < 180 else { return }
      let assets = PHAsset.fetchAssets(in: collection, options: imageOptions)
      guard assets.count > 0 else { return }
      let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let displayTitle = title.isEmpty ? "未命名相簿" : title
      let ref = Self.prefix + "album:" + collection.localIdentifier
      if let cover = assets.firstObject?.localIdentifier { covers[ref] = cover }
      items.append([
        "id": Self.stableID(ref),
        "title": displayTitle,
        "subtitle": "\(assets.count) 张照片",
        "reference": ref,
        "kind": "folder",
        "overview": ""
      ])
    }
    items.sort { ($0["title"] as? String ?? "").localizedStandardCompare($1["title"] as? String ?? "") == .orderedAscending }
    return (items, covers)
  }

  private nonisolated static func searchAlbums(query: String) -> ([[String: Any]], [String: String]) {
    let (all, covers) = listAlbums()
    let filtered = all.filter { ($0["title"] as? String ?? "").localizedCaseInsensitiveContains(query) }
    return (filtered, covers)
  }

  private nonisolated static func fetchPhotosPage(reference: String, page: Int, pageSize: Int) -> ([[String: Any]], String?) {
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

    let fetched: PHFetchResult<PHAsset>
    if reference == Self.prefix + "recents" {
      options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
      fetched = PHAsset.fetchAssets(with: options)
    } else if reference == Self.prefix + "favorites" {
      options.predicate = NSPredicate(
        format: "mediaType == %d AND favorite == YES",
        PHAssetMediaType.image.rawValue
      )
      fetched = PHAsset.fetchAssets(with: options)
    } else if reference.hasPrefix(Self.prefix + "album:") {
      let albumID = String(reference.dropFirst((Self.prefix + "album:").count))
      let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil)
      guard let collection = collections.firstObject else { return ([], nil) }
      options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
      fetched = PHAsset.fetchAssets(in: collection, options: options)
    } else {
      return ([], nil)
    }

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
      let ref = Self.prefix + "asset:" + asset.localIdentifier
      let dateText = asset.creationDate.map { formatter.string(from: $0) } ?? "照片"
      let subtitle = "\(asset.pixelWidth) × \(asset.pixelHeight)"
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
        targetSize: CGSize(width: 640, height: 640),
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
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        {
          continuation.resume(returning: jpeg)
        } else {
          continuation.resume(throwing: MTVError.message("无法生成照片缩略图"))
        }
      }
    }
  }

  private nonisolated static func requestFullImageData(localIdentifier: String) async throws -> Data {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = assets.firstObject else { throw MTVError.message("找不到照片") }
    return try await withCheckedThrowingContinuation { continuation in
      let options = PHImageRequestOptions()
      options.isNetworkAccessAllowed = true
      options.deliveryMode = .highQualityFormat
      options.version = .current
      options.isSynchronous = false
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

  private nonisolated static func stableID(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }
}

