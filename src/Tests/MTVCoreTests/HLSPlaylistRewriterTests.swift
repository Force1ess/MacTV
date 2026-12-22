import Foundation
import Testing
@testable import MTVCore

struct HLSPlaylistRewriterTests {
  @Test func rewritesMasterAndMediaPlaylistsWithinAllowedDomains() throws {
    let base = URL(string: "https://video-h-fkad-zb.drive.quark.cn/stream/index.m3u8?token=abc")!
    let playlist = """
      #EXTM3U
      #EXT-X-VERSION:7
      #EXT-X-MAP:URI="init.mp4?part=0"
      #EXT-X-KEY:METHOD=AES-128,URI="https://video-play-h-zb.drive.quark.cn/keys/k1.key"
      #EXTINF:4.0,
      seg-001.m4s?x=1
      #EXTINF:4.0,
      https://dl-pc-zb.pds.quark.cn/seg-002.m4s
      """
    var registered: [(URL, Bool)] = []
    let rewritten = try HLSPlaylistRewriter.rewrite(
      playlist: playlist,
      baseURL: base,
      allowedDomains: ["quark.cn", "quark.com.cn", "uc.cn"],
      register: { url, isList in
        registered.append((url, isList))
        return "/nonce/r\(registered.count).seg"
      }
    )
    #expect(registered.count == 4)
    #expect(registered[0].0.absoluteString == "https://video-h-fkad-zb.drive.quark.cn/stream/init.mp4?part=0")
    #expect(registered[1].0.absoluteString == "https://video-play-h-zb.drive.quark.cn/keys/k1.key")
    #expect(registered[2].0.absoluteString == "https://video-h-fkad-zb.drive.quark.cn/stream/seg-001.m4s?x=1")
    #expect(registered[3].0.absoluteString == "https://dl-pc-zb.pds.quark.cn/seg-002.m4s")
    #expect(rewritten.contains(#"URI="/nonce/r1.seg""#))
    #expect(rewritten.contains(#"URI="/nonce/r2.seg""#))
    #expect(rewritten.contains("/nonce/r3.seg"))
    #expect(rewritten.contains("/nonce/r4.seg"))
  }

  @Test func rejectsForeignPrivateAndInsecureHLSReferences() {
    let base = URL(string: "https://video-h-fkad-zb.drive.quark.cn/stream/index.m3u8")!
    let badPlaylists = [
      "#EXTM3U\nhttps://attacker.invalid/steal.ts",
      "#EXTM3U\nhttp://video-h-fkad-zb.drive.quark.cn/insecure.ts",
      "#EXTM3U\nhttps://127.0.0.1/internal.ts",
      "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"https://evil.example/key\"",
      "#EXTM3U\nhttps://video-h-fkad-zb.drive.quark.cn:8443/nonstandard-port.ts",
    ]
    for playlist in badPlaylists {
      #expect(throws: Error.self) {
        _ = try HLSPlaylistRewriter.rewrite(
          playlist: playlist,
          baseURL: base,
          allowedDomains: ["quark.cn"],
          register: { _, _ in "/nonce/x" }
        )
      }
    }
  }

  @Test func bilibiliDeviceIdentityAugmentsOnlyApiBilibiliWithoutDuplicatingBuvid3() {
    let identity = BilibiliDeviceIdentity()
    identity.setForTesting(buvid3: "TEST-BUVID3-123", buvid4: "TEST-BUVID4-456")
    let apiURL = URL(string: "https://api.bilibili.com/x/web-interface/search/type?keyword=mac")!
    let otherURL = URL(string: "https://drive.quark.cn/1/clouddrive/file/sort")!

    #expect(identity.augmentedCookie(nil, for: apiURL) == "buvid3=TEST-BUVID3-123; buvid4=TEST-BUVID4-456")
    #expect(identity.augmentedCookie("SESSDATA=abc", for: apiURL) == "SESSDATA=abc; buvid3=TEST-BUVID3-123; buvid4=TEST-BUVID4-456")
    #expect(identity.augmentedCookie("SESSDATA=abc; buvid3=EXISTING", for: apiURL) == "SESSDATA=abc; buvid3=EXISTING")
    #expect(identity.augmentedCookie("SESSDATA=abc", for: otherURL) == "SESSDATA=abc")
    #expect(identity.augmentedCookie(nil, for: otherURL) == nil)
  }
}
