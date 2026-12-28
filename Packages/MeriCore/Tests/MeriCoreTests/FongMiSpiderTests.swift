import XCTest
@testable import MeriCore

/// M2-4 FongMi JS 蜘蛛方言：pdfh/pdfa/pd 兼容层 + 六契约映射 + 蜘蛛加载器 + VodHTTP 引擎。
final class FongMiSpiderTests: XCTestCase {

    func makeEngine() -> (QuickJSEngine, StaticHostBridge) {
        let engine = QuickJSEngine(moduleID: "fongmi.demo::demo")
        engine.siteKey = "demo"
        let bridge = StaticHostBridge()
        engine.installBridge(bridge)
        return (engine, bridge)
    }

    // MARK: - 兼容层（pdfh / pdfa / pd / joinUrl）

    func testShimSelectorChain() throws {
        let (engine, bridge) = makeEngine()
        let spider = """
        function homeContent(filter) {
          var html = "<html><body><ul class='list'>" +
            "<li class='item'><a href='/v/1'>影片一</a><span class='remark'>4K</span></li>" +
            "<li class='item'><a href='https://cdn.demo.example.local/v/2'>影片二</a><span class='remark'>更新至2集</span></li>" +
            "<li id='spec'><a href='/v/3'>影片三</a></li></ul></body></html>";
          var rows = pdfa(html, "body&&.list&&.item");
          return {
            rowCount: rows.length,
            firstText: pdfh(html, "body&&.list&&.item&&a&&Text"),
            firstHref: pd(html, "body&&.list&&.item&&a&&href", "https://demo.example.local/home/index.html"),
            secondHref: pdfh(rows[1], ".item&&a&&href"),
            inner: pdfh(html, "body&&.list&&.item&&span&&Text"),
            idHref: pdfh(html, "body&&#spec&&a&&href"),
            reqProbe: req("https://demo.example.local/data").content.length > 0
          };
        }
        """
        bridge.responses["https://demo.example.local/data"] = "abc"
        try engine.loadSpider(spiderJS: spider, ext: nil, baseURL: nil)
        engine.dialect = .guoappAPI   // 直接调用全局函数验证兼容层
        let obj = try engine.callGlobalFunction(name: "homeContent", args: "false")
        let dict = try XCTUnwrap(obj as? [String: Any])
        XCTAssertEqual(dict["rowCount"] as? Int, 2)
        XCTAssertEqual(dict["firstText"] as? String, "影片一")
        XCTAssertEqual(dict["firstHref"] as? String, "https://demo.example.local/v/1")
        XCTAssertEqual(dict["secondHref"] as? String, "https://cdn.demo.example.local/v/2")
        XCTAssertEqual(dict["inner"] as? String, "4K")
        XCTAssertEqual(dict["idHref"] as? String, "/v/3")
        XCTAssertEqual(dict["reqProbe"] as? Bool, true)
    }

    func testShimScriptContentNotParsed() throws {
        let (engine, _) = makeEngine()
        let spider = """
        function homeContent(filter) {
          var html = "<body><div class='wrap'><script>if(a<b){eval('x');}</script>" +
                     "<p class='out'>安全</p></div></body>";
          return { text: pdfh(html, "body&&.wrap&&.out&&Text"),
                   scriptOuter: pdfh(html, "body&&.wrap&&Tag:script").indexOf("<") === 0 };
        }
        """
        try engine.loadSpider(spiderJS: spider, ext: nil, baseURL: nil)
        engine.dialect = .guoappAPI
        let obj = try engine.callGlobalFunction(name: "homeContent", args: "false")
        let dict = try XCTUnwrap(obj as? [String: Any])
        XCTAssertEqual(dict["text"] as? String, "安全")
        XCTAssertEqual(dict["scriptOuter"] as? Bool, true)
    }

    // MARK: - 六契约映射

    func testSpiderFullContract() async throws {
        let (engine, bridge) = makeEngine()
        let spider = """
        var DB = {
          classes: [{type_id: "d", type_name: "剧集"}, {type_id: "mv", type_name: "电影"}],
          pages: { d: [{vod_id: "s1", vod_name: "演示剧", vod_pic: "https://img.demo.example.local/s1.jpg", vod_remarks: "更新至2集"}] }
        };
        function init(cfg) { host.setLocalStorage("ext", cfg.ext || "empty"); return {}; }
        function homeContent(filter) {
          return { class: DB.classes, filters: { d: [{key: "剧情", name: "剧情", value: [{n: "全部", v: ""}]}] } };
        }
        function categoryContent(tid, pg, filter, extend) {
          return { list: DB.pages[tid] || [], pagecount: 3 };
        }
        function detailContent(id) {
          return { list: [{
            vod_id: id, vod_name: "演示剧", vod_content: "简介", vod_actor: "甲,乙",
            vod_play_from: "线路A$$$线路B",
            vod_play_url: "第1集$https://v.demo.example.local/s1e1.mp4#第2集$https://v.demo.example.local/s1e2.mp4$$$备用$https://b.demo.example.local/s1.mp4"
          }] };
        }
        function searchContent(key, quick) {
          return { list: [{vod_id: "s1", vod_name: "搜索-" + key}] };
        }
        function playerContent(flag, id, vip) {
          return { code: 1, parse: 1, playUrl: "https://parse.demo.example.local/jx/?url=", url: id, header: {"Referer": "https://v.demo.example.local/"} };
        }
        """
        try engine.loadSpider(spiderJS: spider, ext: "rule.json", baseURL: nil)
        XCTAssertEqual(bridge.storage["ext"], "rule.json")   // init(cfg) 已调用

        let categories = try await engine.categories()   // → homeContent
        XCTAssertEqual(categories.map { $0.id }, ["d", "mv"])
        XCTAssertEqual(categories[0].filters["剧情"], ["全部"])

        let (list, hasMore) = try await engine.catalogPage(category: "d", page: 2)  // → categoryContent
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(hasMore)   // page 2 < pagecount 3
        XCTAssertEqual(list[0].originId, "demo:s1")
        XCTAssertEqual(list[0].remark, "更新至2集")

        let detail = try await engine.detail(id: "demo:s1")   // → detailContent
        XCTAssertEqual(detail.item.title, "演示剧")
        XCTAssertEqual(detail.actors, ["甲", "乙"])
        XCTAssertEqual(detail.lines["线路A"]?.count, 2)
        XCTAssertEqual(detail.lines["线路B"]?.count, 1)
        XCTAssertEqual(detail.lines["线路A"]?.first?.raw, "线路A@https://v.demo.example.local/s1e1.mp4")

        let results = try await engine.search(keyword: "演示", page: 1)   // → searchContent
        XCTAssertEqual(results.first?.title, "搜索-演示")

        let source = try await engine.resolveMedia(
            episodeID: "线路A@https://v.demo.example.local/s1e1.mp4")   // → playerContent
        XCTAssertTrue(source.needsParse)
        XCTAssertEqual(source.url.absoluteString,
                       "https://parse.demo.example.local/jx/?url=https://v.demo.example.local/s1e1.mp4")
        XCTAssertEqual(source.headers["Referer"], "https://v.demo.example.local/")
    }

    func testSpiderPlayerDirectURL() async throws {
        let (engine, _) = makeEngine()
        let spider = """
        function homeContent(f) { return {class: []}; }
        function playerContent(flag, id, vip) { return {code: 1, parse: 0, url: id}; }
        """
        try engine.loadSpider(spiderJS: spider, ext: nil, baseURL: nil)
        let source = try await engine.resolveMedia(episodeID: "线路A@https://v.demo.example.local/x.m3u8")
        XCTAssertFalse(source.needsParse)
        XCTAssertEqual(source.format, .hls)
    }

    func testSpiderHomeVideoContent() async throws {
        let (engine, _) = makeEngine()
        let spider = """
        function homeContent(f) { return {class: []}; }
        function homeVideoContent() { return {list: [{vod_id: "h1", vod_name: "推荐位"}]}; }
        """
        try engine.loadSpider(spiderJS: spider, ext: nil, baseURL: nil)
        engine.dialect = .guoappAPI
        let list = try await engine.spiderHomeVod()
        XCTAssertEqual(list.first?.title, "推荐位")
    }

    func testMissingHomeContentRejected() async {
        let (engine, _) = makeEngine()
        XCTAssertNoThrow(try engine.loadSpider(spiderJS: "var x = 1;", ext: nil, baseURL: nil))
        do {
            _ = try await engine.categories()
            XCTFail("未定义 homeContent 应抛错")
        } catch SandboxError.invalidExport {
            // 预期
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    // MARK: - 蜘蛛加载器

    func testLoaderInlineJS() async throws {
        let loader = FongMiSpiderLoader(network: WhitelistNetworkClient(),
                                        cacheRoot: FileManager.default.temporaryDirectory)
        let site = FongMiSite(key: "k", name: "内联", type: 3, api: "js: function homeContent(){return {class:[]};}", engine: .jsSpider, enabled: true)
        let resolved = try await loader.resolve(site: site)
        XCTAssertTrue(resolved.js.hasPrefix("function homeContent"))
    }

    func testLoaderInlineEmptyRejected() async {
        let loader = FongMiSpiderLoader(network: WhitelistNetworkClient(),
                                        cacheRoot: FileManager.default.temporaryDirectory)
        let site = FongMiSite(key: "k", name: "空", type: 3, api: "js:  ", engine: .jsSpider, enabled: true)
        do {
            _ = try await loader.resolve(site: site)
            XCTFail("应抛 inlineEmpty")
        } catch FongMiSpiderLoader.SpiderError.inlineEmpty {
            // 预期
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    func testLoaderDiskCacheHit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spider-cache-\(UUID().uuidString)", isDirectory: true)
        let loader = FongMiSpiderLoader(network: WhitelistNetworkClient(), cacheRoot: root)
        let api = "https://api.demo.example.local/spider.js"
        let key = SHA256.hex(Data(api.utf8)).prefix(24)
        let entry = FongMiSpiderLoader.CacheEntry(url: api, fetchedAt: Date(), js: "function homeContent(){return {class:[]};}")
        let data = try JSONEncoder().encode(entry)
        try data.write(to: root.appendingPathComponent("spider-\(key).json"))
        let site = FongMiSite(key: "k", name: "远程", type: 3, api: api, engine: .jsSpider, enabled: true)
        let resolved = try XCTUnwrap(loader.cached(site: site))
        XCTAssertTrue(resolved.js.contains("homeContent"))
    }

    func testLoaderRejectsNonHTTPAPI() async {
        let loader = FongMiSpiderLoader(network: WhitelistNetworkClient(),
                                        cacheRoot: FileManager.default.temporaryDirectory)
        let site = FongMiSite(key: "k", name: "csp", type: 3, api: "csp_Guard", engine: .jsSpider, enabled: true)
        do {
            _ = try await loader.resolve(site: site)
            XCTFail("应抛 invalidAPI")
        } catch FongMiSpiderLoader.SpiderError.invalidAPI {
            // 预期
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    // MARK: - VodHTTP 引擎（请求构造，离线）

    func testVodHTTPURLBuilding() throws {
        let site = FongMiSite(key: "v1", name: "静态源", type: 0,
                              api: "https://api.demo.example.local/provide/vod/at/json/",
                              engine: .vodHTTP, enabled: true)
        let engine = FongMiVodHTTPEngine(site: site, moduleID: "fongmi.demo", network: WhitelistNetworkClient())
        let url1 = try engine.buildURL(["ac": "videolist", "pg": "1"])
        XCTAssertEqual(url1.absoluteString,
                       "https://api.demo.example.local/provide/vod/at/json?ac=videolist&pg=1")
        let url2 = try engine.buildURL(["ac": "videolist", "ids": "5"])
        XCTAssertTrue(url2.absoluteString.contains("ac=videolist"))
        XCTAssertTrue(url2.absoluteString.contains("ids=5"))
        let siteQ = FongMiSite(key: "v2", name: "带参", type: 0,
                               api: "https://api.demo.example.local/api?token=abc",
                               engine: .vodHTTP, enabled: true)
        let engineQ = FongMiVodHTTPEngine(site: siteQ, moduleID: "fongmi.demo", network: WhitelistNetworkClient())
        let url3 = try engineQ.buildURL(["ac": "list"])
        XCTAssertEqual(url3.absoluteString, "https://api.demo.example.local/api?ac=list&token=abc")
    }
}
