import XCTest
@testable import MeriCore

final class ParserTests: XCTestCase {

    // MARK: - JSONC

    func testJSONCStripsLineComments() throws {
        let text = """
        // 头部注释
        {
            // 行内注释
            "spider": "http://example.com/x.jar;md5;ABC123", // 尾注释
            "sites": [ {"name": "测试站", "type": 0, "api": "https://a.b/c"} ]
        }
        """
        let obj = try JSONC.parseObject(text)
        XCTAssertEqual(obj["sites"] as? [[String: Any]] ?? [], obj["sites"] as? [[String: Any]])
        XCTAssertEqual((obj["spider"] as? String)?.hasPrefix("http://example.com/x.jar"), true)
    }

    func testJSONCCommentInsideStringPreserved() throws {
        let text = #"{"notice": "https://a.com//path"}"#
        let obj = try JSONC.parseObject(text)
        XCTAssertEqual(obj["notice"] as? String, "https://a.com//path")
    }

    // MARK: - FongMi

    func testFongMiSpiderMD5Parsing() throws {
        let config = FongMiConfigParser.build(from: [
            "spider": "http://xhztv.top/xhz/Yoursmile.jar;md5;69DADB1234567890ABCDEF1234567890"
        ])
        XCTAssertEqual(config.spider, "http://xhztv.top/xhz/Yoursmile.jar")
        XCTAssertEqual(config.spiderMD5, "69DADB1234567890ABCDEF1234567890")
    }

    func testFongMiSiteClassification() {
        XCTAssertEqual(FongMiConfigParser.classify(type: 0, api: "https://a.b/api"), .vodHTTP)
        XCTAssertEqual(FongMiConfigParser.classify(type: 1, api: "https://a.b/api?vod#"), .vodHTTP)
        XCTAssertEqual(FongMiConfigParser.classify(type: 4, api: "https://a.b"), .vodHTTP)
        XCTAssertEqual(FongMiConfigParser.classify(type: 3, api: "https://a.b/drpy2.min.js"), .jsSpider)
        XCTAssertEqual(FongMiConfigParser.classify(type: 3, api: "js_csp_demo"), .jsSpider)
        XCTAssertEqual(FongMiConfigParser.classify(type: 3, api: "csp_XPathGuard"), .needCloudBridge)
        XCTAssertEqual(FongMiConfigParser.classify(type: 3, api: "http://a.b/mod.jar"), .needCloudBridge)
        XCTAssertEqual(FongMiConfigParser.classify(type: 2, api: "anything"), .incompatible)
    }

    func testFongMiFullParseFromXhzShape() throws {
        let sample = """
        // 订阅头注释
        {
          "spider": "http://xhztv.top/xhz/Yoursmile.jar;md5;69DADB1234567890ABCDEF1234567890",
          "wallpaper": "http://xhztv.top/xhz/wall.jpg",
          "sites": [
            {"key": "static", "name": "静态站", "type": 0, "api": "https://api.example.org/vod"},
            {"key": "js", "name": "JS站", "type": 3, "api": "https://cdn.example.org/spider.js"},
            {"key": "jar", "name": "JAR站", "type": 3, "api": "csp_Yoursmile"}
          ],
          "parses": [{"name": "Json并发", "type": 1, "url": "https://jx.example.org/?url="}]
        }
        """
        let config = try FongMiConfigParser.parse(sample)
        XCTAssertEqual(config.sites.count, 3)
        XCTAssertEqual(config.sites[0].engine, .vodHTTP)
        XCTAssertTrue(config.sites[0].enabled)
        XCTAssertEqual(config.sites[1].engine, .jsSpider)
        XCTAssertEqual(config.sites[2].engine, .needCloudBridge)
        XCTAssertFalse(config.sites[2].enabled)  // 不可用默认关闭
        XCTAssertEqual(config.parses.count, 1)
        XCTAssertEqual(config.spiderMD5, "69DADB1234567890ABCDEF1234567890")
    }

    // MARK: - VodText

    func testVodTextMultiLineParsing() {
        let lines = VodTextParser.parseLines(
            playFrom: "线路一$$$线路二",
            playURL: "第01集$https://a/1.mp4#第02集$https://a/2.mp4$$$备用1$https://b/1.mp4",
            sourceId: "s", originId: "o"
        )
        XCTAssertEqual(lines["线路一"]?.count, 2)
        XCTAssertEqual(lines["线路二"]?.first?.raw, "https://b/1.mp4")
        let episodes = VodTextParser.episodes(from: lines, sourceId: "s", originId: "o")
        XCTAssertEqual(episodes["线路一"]?.first?.lineName, "线路一")
        XCTAssertTrue(episodes["线路一"]?.first?.id.hasPrefix("s::o::ep:") ?? false)
    }

    func testResolvePlayURLPrefixes() {
        let parses = [FongMiParse(name: "Json并发", type: 1, url: "https://jx.example.org/?url=")]
        let (url1, parse1, parser1) = VodTextParser.resolvePlayURL("jx:Json并发", parses: parses)
        XCTAssertTrue(parse1); XCTAssertEqual(parser1, "Json并发"); XCTAssertNotNil(url1)
        let (_, parse2, _) = VodTextParser.resolvePlayURL("https://direct.example.org/v.mp4", parses: parses)
        XCTAssertFalse(parse2)
    }

    // MARK: - Live

    func testLiveTXT() {
        let txt = """
        央视,#genre#
        CCTV-1,http://a.example.org/1.m3u8#线路1#http://b.example.org/1.m3u8#线路2
        卫视,#genre#
        湖南卫视,http://c.example.org/hn.m3u8
        """
        let groups = LiveTextParser.parseTXT(txt)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].channels.count, 1)
        XCTAssertEqual(groups[0].channels[0].urls.count, 2)
    }

    func testLiveM3U() {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-logo="http://logo/1.png" group-title="央视",CCTV-1
        http://a.example.org/1.m3u8
        """
        let groups = LiveTextParser.parseM3U(m3u)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].name, "央视")
        XCTAssertEqual(groups[0].channels[0].name, "CCTV-1")
    }

    // MARK: - Format

    func testFormatInference() {
        XCTAssertEqual(MediaFormat.infer(urlString: "http://x/y.m3u8"), .hls)
        XCTAssertEqual(MediaFormat.infer(urlString: "http://127.0.0.1:6199/hash/0/stream"), .other)
        XCTAssertEqual(MediaFormat.infer(urlString: "http://x/movie.mkv"), .mkv)
        XCTAssertEqual(MediaFormat.infer(urlString: "rtsp://x/live"), .rtsp)
    }
}
