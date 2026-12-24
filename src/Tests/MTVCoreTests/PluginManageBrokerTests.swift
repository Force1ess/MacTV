import Foundation
import Testing
@testable import MTVCore

struct PluginManageBrokerTests {
  private final class CaptureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lastContentType: String?
    nonisolated(unsafe) static var lastBody: String?
    nonisolated(unsafe) static var lastCookie: String?
    nonisolated(unsafe) static var lastMethod: String?

    override class func canInit(with request: URLRequest) -> Bool {
      request.url?.host == "manage.example.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      Self.lastMethod = request.httpMethod
      Self.lastContentType = request.value(forHTTPHeaderField: "Content-Type")
      Self.lastCookie = request.value(forHTTPHeaderField: "Cookie")
      var data = request.httpBody
      if data == nil, let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buf = Data()
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { chunk.deallocate() }
        while stream.hasBytesAvailable {
          let read = stream.read(chunk, maxLength: 4096)
          if read <= 0 { break }
          buf.append(chunk, count: read)
        }
        data = buf
      }
      Self.lastBody = data.flatMap { String(data: $0, encoding: .utf8) }
      let payload = Data(#"{"code":0,"status":200}"#.utf8)
      client?.urlProtocol(
        self,
        didReceive: HTTPURLResponse(
          url: request.url!, statusCode: 200, httpVersion: nil,
          headerFields: ["Content-Type": "application/json"])!,
        cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: payload)
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  private func bilibiliLikeManifest() throws -> PluginManifest {
    try JSONDecoder().decode(
      PluginManifest.self,
      from: Data(#"""
      {
        "id": "test.manage.bili",
        "name": "BiliManage",
        "version": "1.0.0",
        "apiVersion": 1,
        "entry": "plugin.js",
        "domains": ["manage.example.test", "passport.example.test"],
        "capabilities": ["browse", "login", "manage"],
        "authentication": {
          "issuerDomains": ["passport.example.test"],
          "sessionDomains": ["manage.example.test"],
          "qrDomains": ["passport.example.test"],
          "cookieNames": ["SESSDATA", "bili_jct"],
          "requiredCookieNames": ["SESSDATA"],
          "challengePaths": ["/qr/start"],
          "credentialPaths": ["/qr/poll"],
          "successCodePath": ["code"],
          "successCode": 0
        },
        "postEndpoints": [
          {
            "host": "manage.example.test",
            "path": "/x/v2/history/toview/add",
            "encoding": "form",
            "csrfCookie": "bili_jct",
            "actions": ["manage"]
          },
          {
            "host": "manage.example.test",
            "path": "/1/clouddrive/file/delete",
            "actions": ["manage"]
          }
        ]
      }
      """#.utf8))
  }

  @Test func nativeCSRFInjectionOverwritesSpoofedValueAndBlocksWrongAction() throws {
    let manifest = try bilibiliLikeManifest()
    try manifest.validate()
    let session = PluginSession(
      pluginID: manifest.id,
      domains: ["manage.example.test"],
      cookie: "SESSDATA=session_fixture_only; bili_jct=native_csrf_fixture")

    // 1. Authorized manage action injects real csrf natively and form-encodes body
    let manageBroker = try PluginNetworkBroker(manifest: manifest, action: "manage", credential: session)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CaptureProtocol.self]
    manageBroker.useConfigurationForTesting(config)

    let reply = manageBroker.request(
      "https://manage.example.test/x/v2/history/toview/add",
      optionsJSON: #"{"authenticated":true,"method":"POST","body":{"bvid":"BV1xx411c7mD","csrf":"js_spoofed"}}"#)
    let json = try #require(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    #expect(json["status"] as? Int == 200)
    #expect(CaptureProtocol.lastMethod == "POST")
    #expect(CaptureProtocol.lastContentType == "application/x-www-form-urlencoded; charset=utf-8")
    #expect(CaptureProtocol.lastBody == "bvid=BV1xx411c7mD&csrf=native_csrf_fixture")
    #expect(CaptureProtocol.lastCookie?.contains("bili_jct=native_csrf_fixture") == true)

    // 2. Unauthenticated request to csrfCookie endpoint is rejected
    let unauthReply = manageBroker.request(
      "https://manage.example.test/x/v2/history/toview/add",
      optionsJSON: #"{"authenticated":false,"method":"POST","body":{"bvid":"BV1xx411c7mD"}}"#)
    #expect(unauthReply.contains("error"))

    // 3. Same endpoint is rejected during browse action
    let browseBroker = try PluginNetworkBroker(manifest: manifest, action: "browse", credential: session)
    browseBroker.useConfigurationForTesting(config)
    let wrongActionReply = browseBroker.request(
      "https://manage.example.test/x/v2/history/toview/add",
      optionsJSON: #"{"authenticated":true,"method":"POST","body":{"bvid":"BV1xx411c7mD"}}"#)
    #expect(wrongActionReply.contains("error"))

    // 4. Missing bili_jct cookie in session is rejected cleanly
    let noCsrfSession = PluginSession(
      pluginID: manifest.id, domains: ["manage.example.test"], cookie: "SESSDATA=only_sess")
    let noCsrfBroker = try PluginNetworkBroker(manifest: manifest, action: "manage", credential: noCsrfSession)
    noCsrfBroker.useConfigurationForTesting(config)
    let missingCsrfReply = noCsrfBroker.request(
      "https://manage.example.test/x/v2/history/toview/add",
      optionsJSON: #"{"authenticated":true,"method":"POST","body":{"bvid":"BV1xx411c7mD"}}"#)
    #expect(missingCsrfReply.contains("error"))

    // 5. JSON POST endpoint (/file/delete) sends JSON body under manage action
    let quarkDeleteReply = manageBroker.request(
      "https://manage.example.test/1/clouddrive/file/delete?pr=ucpro&fr=pc",
      optionsJSON: #"{"authenticated":true,"method":"POST","body":{"action_type":2,"filelist":["fid123"],"exclude_fids":[]}}"#)
    let quarkJSON = try #require(JSONSerialization.jsonObject(with: Data(quarkDeleteReply.utf8)) as? [String: Any])
    #expect(quarkJSON["status"] as? Int == 200)
    #expect(CaptureProtocol.lastContentType == "application/json")
    #expect(CaptureProtocol.lastBody?.contains("fid123") == true)
  }

  @Test func showcaseManifestQuarkVideosDoNotDuplicateLibraryArtwork() throws {
    let manifestURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("docs/showcase/manifest.json")
    guard FileManager.default.fileExists(atPath: manifestURL.path) else { return }
    let showcaseDir = manifestURL.deletingLastPathComponent()
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
    let library = try #require(raw?["library"] as? [[String: Any]])
    let quark = try #require(raw?["quark"] as? [String: Any])
    let quarkVideos = try #require(quark["videos"] as? [[String: Any]])

    var libraryArt = Set<String>()
    for entry in library {
      if let poster = entry["poster"] as? String {
        libraryArt.insert(poster)
        #expect(FileManager.default.fileExists(atPath: showcaseDir.appendingPathComponent(poster).path))
      }
      if let backdrop = entry["backdrop"] as? String {
        libraryArt.insert(backdrop)
        #expect(FileManager.default.fileExists(atPath: showcaseDir.appendingPathComponent(backdrop).path))
      }
    }
    #expect(quarkVideos.count >= 4)
    for video in quarkVideos {
      let art = try #require(video["artwork"] as? String)
      #expect(!libraryArt.contains(art), "Quark showcase video artwork \(art) duplicates library wall")
      #expect(FileManager.default.fileExists(atPath: showcaseDir.appendingPathComponent(art).path))
    }
  }
}
