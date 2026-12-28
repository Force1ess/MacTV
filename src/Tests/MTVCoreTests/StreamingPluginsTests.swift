import Foundation
import MTVCore
import Testing

struct StreamingPluginsTests {
  @Test func moonlightValidatesHostsParsesAppsAndBuildsStreamArgs() throws {
    #expect(MoonlightCatalog.isValidHost("192.168.1.11"))
    #expect(MoonlightCatalog.isValidHost("gaming-pc.local"))
    #expect(!MoonlightCatalog.isValidHost(""))
    #expect(!MoonlightCatalog.isValidHost("-evil"))
    #expect(!MoonlightCatalog.isValidHost("192.168.1.11; rm -rf /"))

    let output = """
    Redirecting log output to /tmp/Moonlight.log
    Searching for server...
    Desktop
    Steam Big Picture
    The Legend of Zelda
    Desktop
    """
    #expect(MoonlightCatalog.parseAppList(output) == ["Desktop", "Steam Big Picture", "The Legend of Zelda"])

    let args = try #require(MoonlightCatalog.streamArguments(host: "192.168.1.11", app: "Desktop", preset: .uhd60))
    #expect(args == ["stream", "--resolution", "2160", "--fps", "60", "--bitrate", "60000", "--fullscreen", "192.168.1.11", "Desktop"])
    #expect(MoonlightCatalog.streamArguments(host: "--bad", app: "Desktop", preset: .hd60) == nil)
    #expect(MoonlightCatalog.streamArguments(host: "192.168.1.11", app: "--inject", preset: .hd60) == nil)
  }

  @Test func iptvParsesM3UGroupsLogosDeduplicatesAndRejectsUnsafeSchemes() throws {
    let m3u = """
    \u{FEFF}#EXTM3U
    #EXTINF:-1 group-title="🕘️更新时间",2026-08-27 14:06:22
    http://stream.example.com/meta.m3u8
    #EXTINF:-1 tvg-id="CCTV1" tvg-name="CCTV-1" tvg-logo="https://example.com/cctv1.png" group-title="📺央视频道",CCTV-1
    http://stream.example.com/cctv1-a.m3u8
    #EXTINF:-1 group-title="📺央视频道",CCTV-1
    http://stream.example.com/cctv1-b.m3u8
    #EXTINF:-1 group-title="📺央视频道",CCTV-1
    http://stream.example.com/cctv1-a.m3u8
    #EXTINF:-1 group-title="🛰️卫视频道",湖南卫视
    https://stream.example.com/hunan.m3u8
    #EXTINF:-1 group-title="非法",本地文件注入
    file:///etc/passwd
    #EXTINF:-1 group-title="非法",JS注入
    javascript:alert(1)
    """
    let channels = IPTVPlaylist.parseM3U(m3u)
    #expect(channels.count == 2)
    #expect(channels[0].title == "CCTV-1")
    #expect(channels[0].group == "央视频道")
    #expect(channels[0].logoURL?.absoluteString == "https://example.com/cctv1.png")
    #expect(channels[0].backupURLs.map(\.absoluteString) == ["http://stream.example.com/cctv1-b.m3u8"])
    #expect(channels[0].candidateURLs.count == 2)
    #expect(channels[1].title == "湖南卫视")
    #expect(IPTVPlaylist.groups(in: channels) == ["央视频道", "卫视频道"])
  }

  @Test func youtubeValidatesIDsAndParsesYTDLPFlatJSON() throws {
    #expect(YouTubeCatalog.isValidVideoID("1G2UdU85llo"))
    #expect(!YouTubeCatalog.isValidVideoID("short"))
    #expect(!YouTubeCatalog.isValidVideoID("../etc/pass"))
    #expect(!YouTubeCatalog.isValidVideoID("bad!id12345"))
    #expect(!YouTubeCatalog.isValidVideoID("bad id 1234"))

    #expect(YouTubeCatalog.formatDuration(345) == "5:45")
    #expect(YouTubeCatalog.formatDuration(3665) == "1:01:05")
    #expect(YouTubeCatalog.formatViews(25_000) == "2.5 万次观看")

    let json = """
    {
      "entries": [
        {
          "id": "1G2UdU85llo",
          "title": "4K HDR Demo",
          "channel": "Demo Channel",
          "duration": 345,
          "view_count": 120000,
          "thumbnails": [{"url": "https://i.ytimg.com/vi/1G2UdU85llo/maxresdefault.jpg"}]
        },
        {
          "id": "bad id!",
          "title": "Should Be Rejected"
        }
      ]
    }
    """
    let parsed = try YouTubeCatalog.parseSearchJSON(Data(json.utf8))
    #expect(parsed.count == 1)
    #expect(parsed[0].id == "1G2UdU85llo")
    #expect(parsed[0].title == "4K HDR Demo")
    #expect(parsed[0].thumbnailURL.absoluteString == "https://i.ytimg.com/vi/1G2UdU85llo/maxresdefault.jpg")
    #expect(YouTubeCatalog.resolveArguments(videoID: "bad-id") == nil)
    let resArgs = try #require(YouTubeCatalog.resolveArguments(videoID: "1G2UdU85llo", proxy: "http://127.0.0.1:7890"))
    #expect(resArgs.contains("--proxy"))
    #expect(resArgs.contains("https://www.youtube.com/watch?v=1G2UdU85llo"))

    let playbackJSON = """
    {
      "formats": [
        {"protocol": "https", "ext": "mp4", "height": 360, "vcodec": "avc1", "acodec": "mp4a", "url": "https://cdn.example.com/360.mp4"},
        {"protocol": "m3u8_native", "ext": "mp4", "height": 1080, "manifest_url": "https://manifest.googlevideo.com/api/manifest/hls_variant/1080.m3u8"},
        {"protocol": "m3u8_native", "ext": "mp4", "height": 2160, "manifest_url": "https://manifest.googlevideo.com/api/manifest/hls_variant/2160.m3u8"}
      ]
    }
    """
    let bestURL = try YouTubeCatalog.parsePlaybackURLJSON(Data(playbackJSON.utf8))
    #expect(bestURL?.absoluteString == "https://manifest.googlevideo.com/api/manifest/hls_variant/2160.m3u8")

    let fallbackJSON = """
    {
      "formats": [
        {"protocol": "https", "ext": "mp4", "height": 720, "vcodec": "avc1", "acodec": "mp4a", "url": "https://cdn.example.com/720.mp4"}
      ]
    }
    """
    #expect(try YouTubeCatalog.parsePlaybackURLJSON(Data(fallbackJSON.utf8))?.absoluteString == "https://cdn.example.com/720.mp4")
  }

  @Test func neteaseParsesTracksURLsAndSyncedLRCLyrics() throws {
    let playlistJSON = """
    {
      "code": 200,
      "result": {
        "tracks": [
          {
            "id": 3472139655,
            "name": "因为你还喜欢",
            "artists": [{"name": "歌手甲"}, {"name": "歌手乙"}],
            "album": {"name": "专辑一", "picUrl": "http://p1.music.126.net/abc.jpg"},
            "duration": 215000,
            "fee": 8
          }
        ]
      }
    }
    """
    let tracks = try NetEaseMusicCatalog.parsePlaylistDetailJSON(Data(playlistJSON.utf8))
    #expect(tracks.count == 1)
    #expect(tracks[0].id == "3472139655")
    #expect(tracks[0].artist == "歌手甲 / 歌手乙")
    #expect(tracks[0].coverURL?.absoluteString == "https://p1.music.126.net/abc.jpg?param=400y400")
    #expect(tracks[0].isVIP == false)

    let urlJSON = #"{"code":200,"data":[{"id":3472139655,"url":"http://m701.music.126.net/song.mp3","br":320000}]}"#
    let streamURL = try #require(try NetEaseMusicCatalog.parseSongURLJSON(Data(urlJSON.utf8)))
    #expect(streamURL.scheme == "https")

    let lrc = """
    [00:01.00]第一句歌词
    [00:05.50]第二句歌词
    [00:10.00]第三句歌词
    """
    let lines = NetEaseMusicCatalog.parseLRC(lrc)
    #expect(lines.count == 3)
    #expect(NetEaseMusicCatalog.activeLyricIndex(in: lines, at: 2.0) == 0)
    #expect(NetEaseMusicCatalog.activeLyricIndex(in: lines, at: 6.0) == 1)
    #expect(NetEaseMusicCatalog.activeLyricIndex(in: lines, at: 12.0) == 2)
  }

  @Test func youtubeParsesWebInitialDataAndChromeCookieSession() throws {
    let html = """
    <html><head></head><body><script>var ytInitialData = {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"richGridRenderer":{"contents":[{"richItemRenderer":{"content":{"videoRenderer":{"videoId":"1G2UdU85llo","title":{"runs":[{"text":"Apple TV 4K HDR 实测"}]},"ownerText":{"runs":[{"text":"科技美学"}]},"lengthText":{"simpleText":"12:34"},"thumbnail":{"thumbnails":[{"url":"https://i.ytimg.com/vi/1G2UdU85llo/hq720.jpg"}]}}}}}]}}}}]}}};</script></body></html>
    """
    let feed = YouTubeCatalog.parseWebInitialDataHTML(html)
    #expect(feed.count == 1)
    #expect(feed[0].id == "1G2UdU85llo")
    #expect(feed[0].title == "Apple TV 4K HDR 实测")
    #expect(feed[0].channel == "科技美学")
    #expect(feed[0].durationSeconds == 754)

    let importJSON = """
    {
      "schema": 1,
      "provider": "mtv.youtube",
      "cookies": [
        {"name": "SAPISID", "value": "test-sapisid-val", "domain": ".youtube.com", "path": "/", "hostOnly": false},
        {"name": "__Secure-3PAPISID", "value": "test-3p-val", "domain": ".youtube.com", "path": "/", "hostOnly": false}
      ]
    }
    """
    let session = try ChromePlatformSession.decode(Data(importJSON.utf8))
    #expect(session.pluginID == "mtv.youtube")
    let netscape = YouTubeCookieFormatter.netscapeText(from: session.cookie, expiry: 1900000000)
    #expect(netscape.contains(".youtube.com\tTRUE\t/\tTRUE\t1900000000\t__Secure-3PAPISID\ttest-3p-val"))
  }
}
