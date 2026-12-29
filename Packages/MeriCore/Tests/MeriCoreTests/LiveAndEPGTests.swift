import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MeriCore

/// M4-2 直播解析 + M5-2 EPG 节目单。
final class LiveAndEPGTests: XCTestCase {
    override func setUp() { super.setUp(); StubURLProtocol.reset() }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testM3UDetectionAndParsing() {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-logo="https://img.example.local/cctv.png" group-title="央视",CCTV1
        https://live.example.local/cctv1.m3u8
        #EXTINF:-1 group-title="卫视",湖南卫视
        https://live.example.local/hunan.m3u8
        """
        XCTAssertTrue(LiveTextParser.isM3U("\u{FEFF}\n" + m3u))
        let groups = LiveTextParser.parseM3U(m3u)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].name, "央视")
        XCTAssertEqual(groups[0].channels.first?.name, "CCTV1")
        XCTAssertEqual(groups[0].channels.first?.logo?.host, "img.example.local")
        XCTAssertEqual(groups[1].channels.first?.name, "湖南卫视")
    }

    func testTXTGroupsAndMultiLineChannels() {
        let txt = """
        央视,#genre#
        CCTV1,https://a.example.local/1.m3u8#主线路#https://b.example.local/1.m3u8#备用
        卫视,#genre#
        浙江卫视,https://a.example.local/zj.m3u8#主线路
        """
        XCTAssertFalse(LiveTextParser.isM3U(txt))
        let groups = LiveTextParser.parseTXT(txt)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].name, "央视")
        XCTAssertEqual(groups[0].channels.first?.urls.count, 2)
        XCTAssertEqual(groups[0].channels.first?.urls[1].line, "备用")
    }

    func testFongMiConfigLivesEmbeddedAndRemote() {
        let json = """
        {
          "spider": "http://x.example.local/Yoursmile.jar;md5;ABCDEF",
          "sites": [],
          "parses": [],
          "lives": [
            {"name": "内置直播", "group": "央视,#genre#\\nCCTV1,https://a.example.local/1.m3u8#主"},
            {"name": "订阅1", "url": ["https://list.example.local/live.txt"], "epg": "https://epg.example.local/epg.xml"}
          ]
        }
        """
        let config = try! FongMiConfigParser.parse(json)
        XCTAssertEqual(config.liveGroups.count, 1)
        XCTAssertEqual(config.liveGroups[0].name, "内置直播")
        XCTAssertEqual(config.liveGroups[0].channels.first?.name, "CCTV1")
        XCTAssertEqual(config.liveSources.count, 1)
        XCTAssertEqual(config.liveSources[0].urls.first?.host, "list.example.local")
        XCTAssertEqual(config.liveSources[0].epgURL?.host, "epg.example.local")
    }

    func testEPGJSONAndCurrentNext() {
        let json = """
        [
          {"title":"早间新闻","start":"2026-12-27T00:00:00Z","end":"2026-12-27T02:00:00Z"},
          {"title":"午间剧场","start":"2026-12-27T02:00:00Z","end":"2026-12-27T04:00:00Z"}
        ]
        """
        let programs = EPGParser.parse(json)
        XCTAssertEqual(programs.count, 2)
        let at = ISO8601DateFormatter().date(from: "2026-12-27T01:00:00Z")!
        let pair = EPGParser.currentAndNext(programs, at: at)
        XCTAssertEqual(pair.current?.title, "早间新闻")
        XCTAssertEqual(pair.next?.title, "午间剧场")
    }

    func testEPGXMLTVAndClient() async throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <tv>
          <programme start="20261227080000 +0800" stop="20261227100000 +0800" channel="c1">
            <title>新闻联播</title><desc>测试节目</desc>
          </programme>
        </tv>
        """
        let programs = EPGParser.parse(xml)
        XCTAssertEqual(programs.count, 1)
        XCTAssertEqual(programs[0].title, "新闻联播")
        XCTAssertEqual(programs[0].channelID, "c1")
        XCTAssertEqual(programs[0].desc, "测试节目")

        StubURLProtocol.handler = { _ in (200, Data(xml.utf8)) }
        let network = WhitelistNetworkClient(policy: .init(strictWhitelist: false), session: makeSession())
        let fetched = try await EPGClient(network: network).fetch(
            url: URL(string: "https://epg.example.local/epg.xml")!,
            whitelist: HostsWhitelist(hosts: ["epg.example.local"]))
        XCTAssertEqual(fetched.first?.title, "新闻联播")
    }
}
