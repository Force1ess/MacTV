import Foundation
import Testing

@testable import MTVCore

struct PluginTests {
  @Test func watchlistCapabilityRequiresResolver() throws {
    var value = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.watchlist"))
    value.capabilities = ["browse", "watchlist"]
    #expect(throws: (any Error).self) { try value.validate() }
    value.capabilities.append("resolve"); try value.validate()
  }
  @Test func lookupCapabilityRequiresResolver() throws {
    var value = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.lookup"))
    value.capabilities.append("lookup")
    #expect(throws: (any Error).self) { try value.validate() }
    value.capabilities.append("resolve"); try value.validate()
  }
  @Test func internalLocalSourceCannotBeAPluginIdentityOrNormalizedContent() throws {
    let rogue = try JSONDecoder().decode(PluginManifest.self, from: manifest("local"))
    #expect(throws: (any Error).self) { try rogue.validate() }
    let file = MediaItem(id: "rogue", title: "Rogue", url: "file:///not-read-by-this-test.mp4", source: "local")
    #expect(throws: (any Error).self) { try PluginContentValidator.normalize([file], manifest: rogue) }
    let valid = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.source"))
    #expect(try PluginContentValidator.normalize([file], manifest: valid).first?.source == "test.source")
  }
  @Test func partCollectionsRequireFolderCapabilityAndBoundedReferences() throws {
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.parts"))
    var item = MediaItem(id: "video", title: "Video", source: "spoofed", collectionReference: "opaque-parts")
    #expect(throws: (any Error).self) { try PluginContentValidator.normalize([item], manifest: manifest) }
    manifest.capabilities.append("folders")
    let result = try PluginContentValidator.normalize([item], manifest: manifest)
    #expect(result.first?.collectionReference == "opaque-parts")
    #expect(result.first?.source == manifest.id)
    #expect(result.first?.isFolder == false)
    for reference in ["", String(repeating: "a", count: 513), "bad\nvalue"] {
      item.collectionReference = reference
      #expect(throws: (any Error).self) { try PluginContentValidator.normalize([item], manifest: manifest) }
    }
    item.collectionReference = "opaque-parts"; item.kind = .folder; item.reference = "folder"
    #expect(throws: (any Error).self) { try PluginContentValidator.normalize([item], manifest: manifest) }
    let old = Data(#"{"id":"old","title":"Old","subtitle":"","overview":"","source":"test.parts"}"#.utf8)
    #expect(try JSONDecoder().decode(MediaItem.self, from: old).collectionReference == nil)
  }
  @Test func postAuthorizationIsExactAndCannotTargetMutationEndpoints() throws {
    let endpoint = PluginPOSTEndpoint(host: "api.example.test", path: "/file/play")
    try endpoint.validate(domains: ["api.example.test"])
    #expect(endpoint.permits(URL(string: "https://api.example.test/file/play?pr=pc")!))
    for address in [
      "https://api.example.test/file/delete", "https://evil.test/file/play",
      "https://api.example.test.evil.test/file/play", "http://api.example.test/file/play",
      "https://api.example.test:9999/file/play", "https://api.example.test/file/play/../delete",
    ] {
      #expect(!endpoint.permits(URL(string: address)!))
    }
    for path in ["/file/../delete", "/file/%2e%2e/delete", "/file/play?path=delete", "/file//play"]
    {
      #expect(throws: (any Error).self) {
        try PluginPOSTEndpoint(host: "api.example.test", path: path).validate(domains: [
          "api.example.test"
        ])
      }
    }
  }
  @Test func foldersRequireCapabilityAndOpaqueReferenceWithoutLocalURL() throws {
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.folders"))
    let folder = MediaItem(
      id: "folder", title: "Folder", source: "local", reference: "opaque-id", kind: .folder)
    #expect(throws: (any Error).self) {
      try PluginContentValidator.normalize([folder], manifest: manifest)
    }
    manifest.capabilities.append("folders")
    try manifest.validate()
    let result = try PluginContentValidator.normalize([folder], manifest: manifest)
    #expect(result.first?.source == manifest.id)
    #expect(result.first?.isFolder == true)
    var local = folder
    local.url = "file:///Users/private"
    #expect(throws: (any Error).self) {
      try PluginContentValidator.normalize([local], manifest: manifest)
    }
    var missing = folder
    missing.reference = nil
    #expect(throws: (any Error).self) {
      try PluginContentValidator.normalize([missing], manifest: manifest)
    }
  }
  private func manifest(_ id: String, developerOnly: Bool = false) -> Data {
    try! JSONSerialization.data(withJSONObject: [
      "id": id, "name": "Example", "version": "1", "apiVersion": 1, "entry": "plugin.js",
      "domains": [], "capabilities": ["browse"], "presentation": ["developerOnly": developerOnly],
    ])
  }
  @Test func catalogFindsNewModuleWithoutSwiftRegistration() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let plugin = root.appendingPathComponent("new-module")
    try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
    try manifest("test.new-module").write(to: plugin.appendingPathComponent("manifest.json"))
    try Data("const plugin={handle(){return {items:[]}}}".utf8).write(
      to: plugin.appendingPathComponent("plugin.js"))
    let result = try PluginCatalog.load(root: root)
    #expect(result.plugins.map(\.id) == ["test.new-module"])
    #expect(result.issues.isEmpty)
  }
  @Test func developerModulesRequireExplicitMode() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let plugin = root.appendingPathComponent("dev")
    try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
    try manifest("test.dev", developerOnly: true).write(
      to: plugin.appendingPathComponent("manifest.json"))
    try Data("const plugin={handle(){return {items:[]}}}".utf8).write(
      to: plugin.appendingPathComponent("plugin.js"))
    #expect(try PluginCatalog.load(root: root).plugins.isEmpty)
    #expect(try PluginCatalog.load(root: root, developerMode: true).plugins.count == 1)
  }
  @Test func catalogRejectsExternalSymlink() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: outside)
    }
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("escape"), withDestinationURL: outside)
    let result = try PluginCatalog.load(root: root)
    #expect(result.plugins.isEmpty)
    #expect(result.issues.count == 1)
  }
  @Test func playbackSubdomainsHaveBoundary() {
    #expect(
      NetworkPolicy.permitsPlayback(
        URL(string: "https://cdn.bilivideo.com/video.mp4")!, domains: ["bilivideo.com"]))
    #expect(
      !NetworkPolicy.permitsPlayback(
        URL(string: "https://bilivideo.com.attacker.test/video.mp4")!, domains: ["bilivideo.com"]))
    #expect(
      !NetworkPolicy.permitsPlayback(
        URL(string: "https://evilbilivideo.com/video.mp4")!, domains: ["bilivideo.com"]))
    #expect(
      !NetworkPolicy.permitsPlayback(
        URL(string: "file:///tmp/test.mp4")!, domains: ["bilivideo.com"]))
  }
  @Test func pluginCannotSpoofLocalSourceOrReadLocalArtwork() throws {
    let manifest = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.content"))
    let spoofed = MediaItem(id: "1", title: "Item", source: "local")
    let normalized = try PluginContentValidator.normalize([spoofed, spoofed], manifest: manifest)
    #expect(normalized.count == 1)
    #expect(normalized[0].source == "test.content")
    let fakeSeries = MediaItem(id: "series", title: "Fake", kind: .series)
    #expect(throws: (any Error).self) {
      try PluginContentValidator.normalize([fakeSeries], manifest: manifest)
    }
    let spoofedMetadata = MediaItem(
      id: "metadata", title: "Fake",
      localMetadata: LocalMediaMetadata(
        seriesTitle: "Local", seriesRoot: "/private", season: 1, episode: 1))
    #expect(
      try PluginContentValidator.normalize([spoofedMetadata], manifest: manifest).first?
        .localMetadata == nil)
    let artwork = MediaItem(id: "2", title: "Bad", poster: "file:///private/fixture/private.png")
    #expect(throws: (any Error).self) {
      try PluginContentValidator.normalize([artwork], manifest: manifest)
    }
  }
  @Test func bundledPluginManifestsLoadAndValidate() throws {
    let integrations = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("integrations")
    let catalog = try PluginCatalog.load(root: integrations)
    #expect(catalog.issues.isEmpty)
    let ids = Set(catalog.plugins.map(\.id))
    #expect(ids.contains("mtv.bilibili"))
    #expect(ids.contains("mtv.quark"))
    let bili = try #require(catalog.plugins.first { $0.id == "mtv.bilibili" })
    #expect(bili.manifest.allowedPlaybackPorts == Set([443, 4483, 8082]))
  }
  @Test func playbackPortsValidationAndBoundary() throws {
    let mcdn = URL(string: "https://xy123.mcdn.bilivideo.cn:8082/v1/resource/test.m4s")!
    let pcdn = URL(string: "https://node.edge.mountaintoys.cn:4483/upgcxcode/test.m4s")!
    let undeclared = URL(string: "https://xy123.mcdn.bilivideo.cn:8443/v1/resource/test.m4s")!
    let domains = ["bilivideo.cn", "edge.mountaintoys.cn"]
    #expect(!NetworkPolicy.permitsPlayback(mcdn, domains: domains))
    #expect(NetworkPolicy.permitsPlayback(mcdn, domains: domains, allowedPorts: [443, 4483, 8082]))
    #expect(NetworkPolicy.permitsPlayback(pcdn, domains: domains, allowedPorts: [443, 4483, 8082]))
    #expect(!NetworkPolicy.permitsPlayback(undeclared, domains: domains, allowedPorts: [443, 4483, 8082]))
    let req = try RemotePlaybackRequest(
      url: mcdn, domains: domains,
      headers: ["Referer": "https://www.bilibili.com/", "User-Agent": "MTV test"],
      referer: "https://www.bilibili.com/", allowedPorts: [443, 4483, 8082])
    #expect(req.permits(pcdn))
    #expect(!req.permits(undeclared))
    var bad = try JSONDecoder().decode(PluginManifest.self, from: manifest("test.ports"))
    bad.playbackDomains = ["bilivideo.cn"]
    bad.playbackPorts = [80]
    #expect(throws: (any Error).self) { try bad.validate() }
    bad.playbackPorts = [443, 443]
    #expect(throws: (any Error).self) { try bad.validate() }
    bad.playbackDomains = nil
    bad.playbackPorts = [443, 8082]
    #expect(throws: (any Error).self) { try bad.validate() }
  }

  @Test func postEndpointEnforcesActionScopeFormEncodingAndCSRFValidation() throws {
    let auth = PluginAuthentication(
      issuerDomains: ["passport.example.test"],
      sessionDomains: ["api.example.test"],
      qrDomains: ["passport.example.test"],
      cookieNames: ["SESSDATA", "bili_jct"],
      requiredCookieNames: ["SESSDATA"],
      challengePaths: ["/qr/start"],
      credentialPaths: ["/qr/poll"],
      successCodePath: ["code"],
      successCode: 0)
    let manageEndpoint = PluginPOSTEndpoint(
      host: "api.example.test", path: "/x/v2/history/toview/add",
      encoding: "form", csrfCookie: "bili_jct", actions: ["manage"])
    try manageEndpoint.validate(domains: ["api.example.test"], authentication: auth)
    #expect(manageEndpoint.permits(URL(string: "https://api.example.test/x/v2/history/toview/add")!, action: "manage"))
    #expect(!manageEndpoint.permits(URL(string: "https://api.example.test/x/v2/history/toview/add")!, action: "browse"))
    #expect(!manageEndpoint.permits(URL(string: "https://api.example.test/x/v2/history/toview/add")!, action: "resolve"))
    #expect(!manageEndpoint.permits(URL(string: "https://api.example.test/x/v2/history/toview/add")!, action: nil))

    // Reject undeclared CSRF cookie or invalid encoding
    #expect(throws: (any Error).self) {
      try PluginPOSTEndpoint(
        host: "api.example.test", path: "/x/v2/history/toview/add",
        encoding: "form", csrfCookie: "undeclared_cookie", actions: ["manage"]
      ).validate(domains: ["api.example.test"], authentication: auth)
    }
    #expect(throws: (any Error).self) {
      try PluginPOSTEndpoint(
        host: "api.example.test", path: "/x/v2/history/toview/add",
        encoding: "multipart"
      ).validate(domains: ["api.example.test"], authentication: auth)
    }
  }

  @Test func sessionCookieValueAndFormURLEncodingStayScoped() throws {
    let session = PluginSession(
      pluginID: "mtv.bilibili",
      domains: ["api.bilibili.com"],
      cookie: "SESSDATA=secret_sess; bili_jct=csrf_token_123; DedeUserID=42")
    #expect(session.cookieValue(named: "bili_jct", for: URL(string: "https://api.bilibili.com/x/v2/history/toview/add")!) == "csrf_token_123")
    #expect(session.cookieValue(named: "bili_jct", for: URL(string: "https://evil.test/x/v2/history/toview/add")!) == nil)
    #expect(session.cookieValue(named: "missing", for: URL(string: "https://api.bilibili.com/x/v2/history/toview/add")!) == nil)

    let encoded = try #require(PluginNetworkBroker.formURLEncoded(["bvid": "BV1xx411c7mD", "csrf": "a+b/c=d", "type": 2]))
    #expect(String(data: encoded, encoding: .utf8) == "bvid=BV1xx411c7mD&csrf=a%2Bb%2Fc%3Dd&type=2")

    // PlaybackResumeStore.clear removes saved resume position
    let store = PlaybackResumeStore.isolated()
    defer { store.removeTestDomain() }
    store.save(120, for: "movie-1", source: "local", duration: 3600)
    #expect(store.position(for: "movie-1", source: "local") == 120)
    store.clear(for: "movie-1", source: "local")
    #expect(store.position(for: "movie-1", source: "local") == 0)
  }
  @Test func musicPluginAcceptsAppleMusicArtworkAndRejectsInjectedReferences() throws {
    let manifest = PluginManifest(
      id: "community.music", name: "Music", version: "0.1.0", apiVersion: 1,
      entry: "plugin.js", domains: [], capabilities: ["browse", "search", "folders", "library"],
      nativeLibraries: ["music"]
    )
    let validTrack = MediaItem(
      id: "t1", title: "一直很安静", subtitle: "阿桑", source: "community.music",
      reference: "apple-music:track:9B2AECF925B126CB:96255DC711CA2890", kind: .audio,
      artworkReference: "apple-music:track:96255DC711CA2890"
    )
    let normalized = try PluginContentValidator.normalize([validTrack], manifest: manifest)
    #expect(normalized.count == 1)
    #expect(normalized[0].artworkReference == "apple-music:track:96255DC711CA2890")

    for badRef in [
      "apple-music:track:not-hex!",
      "apple-music:track:96255DC711CA2890\"; do shell",
      "apple-music:track:../secret",
      "https://evil.example/art.jpg"
    ] {
      let invalid = MediaItem(
        id: "bad", title: "Bad", source: "community.music",
        reference: "apple-music:track:9B2AECF925B126CB:96255DC711CA2890", kind: .audio,
        artworkReference: badRef
      )
      #expect(throws: Error.self) {
        _ = try PluginContentValidator.normalize([invalid], manifest: manifest)
      }
    }
  }

}
