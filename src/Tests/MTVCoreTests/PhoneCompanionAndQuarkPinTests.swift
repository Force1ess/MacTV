import Foundation
import Testing
@testable import MTVCore

struct PhoneCompanionAndQuarkPinTests {
  @Test func authStoreIssuesVerifiesAndRevokesTokens() throws {
    let suite = "test.companion." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = PhoneCompanionAuthStore(defaults: defaults)
    let pin = store.currentPin
    #expect(pin.count == 4)
    #expect(store.issueToken(forPin: "0000") == nil || pin == "0000")

    let token = try #require(store.issueToken(forPin: pin))
    #expect(store.isAuthorized(token: token))
    #expect(!store.isAuthorized(token: "bad-token"))
    #expect(store.pairedCount == 1)

    store.revokeAll()
    #expect(!store.isAuthorized(token: token))
    #expect(store.pairedCount == 0)
  }

  @Test func inputRouterDetectsBilibiliVideosAndPlainSearch() {
    #expect(PhoneCompanionInputRouter.route("BV1xx411c7mD") == .bilibiliLookup("BV1xx411c7mD"))
    #expect(PhoneCompanionInputRouter.route("看看这个 https://www.bilibili.com/video/BV1GJ411x7h7?p=2") == .bilibiliLookup("BV1GJ411x7h7"))
    #expect(PhoneCompanionInputRouter.route("https://b23.tv/abc1234") == .bilibiliLookup("https://b23.tv/abc1234"))
    #expect(PhoneCompanionInputRouter.route("av170001") == .bilibiliLookup("av170001"))
    #expect(PhoneCompanionInputRouter.route("赛博朋克 边缘行者") == .search("赛博朋克 边缘行者"))
    #expect(PhoneCompanionInputRouter.route("   ") == nil)
  }

  @Test func httpParserExtractsMethodPathBearerAndJSONBody() throws {
    let body = #"{"text":"年会不能停"}"#
    let raw = "POST /api/input?foo=bar HTTP/1.1\r\nHost: Mac-mini.local:18088\r\nAuthorization: Bearer abcdef1234567890abcdef1234567890\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    let req = try #require(PhoneCompanionHTTP.parse(Data(raw.utf8)))
    #expect(req.method == "POST")
    #expect(req.path == "/api/input")
    #expect(req.query["foo"] == "bar")
    #expect(req.bearerToken == "abcdef1234567890abcdef1234567890")
    #expect(String(data: req.body, encoding: .utf8) == body)
  }

  @Test func quarkPinnedFoldersToggleAndMergeWithoutDuplicatingRootFolders() throws {
    let suite = "test.quark.pin." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = QuarkPinnedFoldersStore(defaults: defaults)
    #expect(store.toggle(reference: "fid-root-share", title: "来自：分享") == true)
    #expect(store.toggle(reference: "fid-deep-4k", title: "4K 蓝光电影") == true)
    #expect(store.isPinned(reference: "fid-deep-4k"))

    let rootItems = [
      MediaItem(id: "f1", title: "工具", subtitle: "文件夹", source: "mtv.quark", reference: "fid-tools", kind: .folder),
      MediaItem(id: "f2", title: "来自：分享", subtitle: "文件夹", source: "mtv.quark", reference: "fid-root-share", kind: .folder),
      MediaItem(id: "v1", title: "movie.mkv", subtitle: "4 GB", source: "mtv.quark", reference: "fid-movie", kind: .video)
    ]
    let merged = store.mergeIntoRoot(rootItems)
    #expect(merged.map(\.reference) == ["fid-deep-4k", "fid-root-share", "fid-tools", "fid-movie"])
    #expect(merged[0].subtitle == "已置顶")
    #expect(merged[1].subtitle == "已置顶")

    #expect(store.toggle(reference: "fid-deep-4k", title: "4K 蓝光电影") == false)
    #expect(!store.isPinned(reference: "fid-deep-4k"))
  }
}
