import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MeriCore

/// M3-2 BT 磁力搜索：MiniHTML 选择器 / BtRuleParser v1 规则 / 网络桩搜索。
final class BtRuleSearchTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    let fixtureHTML = """
    <html><body>
    <div class="wrap">
      <!-- 注释应被剔除 -->
      <div class="result">
        <a class="title" href="/detail/1">测试影片 1080p</a>
        <span class="size">1.24 GB</span>
        <span class="seeds">34</span>
        <a class="magnet" href="magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&amp;dn=test">磁力</a>
        <a class="dl" href="/download/1.torrent">下载</a>
      </div>
      <div class="result" data-x="hot">
        <a class="title" href="/detail/2">正则兜底影片</a>
        <span class="size">856 MB</span>
        <span class="seeds">12 种子</span>
        <p>磁力：magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01</p>
      </div>
    </div>
    </body></html>
    """

    func rule(magnet: String = "a.magnet@href") -> BTSearchRule {
        BTSearchRule(
            url: "https://user-owned.example.local/search?q={keyword}",
            page: "&page={page}",
            selectors: [
                "row": ".result",
                "title": "a.title",
                "size": ".size",
                "seeds": ".seeds",
                "magnet": magnet,
                "torrent": "a.dl@href"
            ])
    }

    // MARK: MiniHTML 解析器

    func testMiniHTMLStructure() {
        let root = MiniHTML.parse(fixtureHTML)
        let results = MiniHTML.select(root, ".result")
        XCTAssertEqual(results.count, 2)
        // script/style 原文保护
        let scriptDoc = MiniHTML.parse("<body><div class='w'><script>if(a<b){eval('x');}</script><p class='out'>OK</p></div></body>")
        let out = MiniHTML.select(scriptDoc, "body&&.w&&p.out").first
        XCTAssertEqual(out.map(MiniHTML.textOf), "OK")
        let script = MiniHTML.select(scriptDoc, "body&&.w&&script").first
        XCTAssertTrue(script.map(MiniHTML.outerOf)?.hasPrefix("<script>") ?? false)
    }

    func testMiniHTMLAttrSelectors() {
        let doc = MiniHTML.parse(#"<a class="lnk" id="spec" data-x="9" href="/v/1">文本</a>"#)
        let node = MiniHTML.select(doc, "a.lnk#spec").first
        XCTAssertNotNil(node)
        XCTAssertEqual(node.flatMap { MiniHTML.attr($0, "href") }, "/v/1")
        XCTAssertEqual(node.flatMap { MiniHTML.attr($0, "data-x") }, "9")
        // [attr=v] 与 [attr]
        XCTAssertEqual(MiniHTML.select(doc, "a[data-x=9]").count, 1)
        XCTAssertEqual(MiniHTML.select(doc, "a[data-x]").count, 1)
        XCTAssertEqual(MiniHTML.select(doc, "a[data-x=8]").count, 0)
        // Text 模式经 extractText 末段剥离（与 BtRuleParser 规则取值一致）
        XCTAssertEqual(BtRuleSearchEngine.extractText(from: doc, selector: "a&&Text"), "文本")
    }

    func testDecodeEntities() {
        XCTAssertEqual(MiniHTML.decodeEntities("A&amp;B&lt;C&nbsp;D&#39;E&#x27;"), "A&B<C D'E'")
    }

    // MARK: BtRuleParser 规则执行

    func testParseResultsSelectors() {
        let results = BtRuleSearchEngine.parseResults(html: fixtureHTML, rule: rule())
        XCTAssertEqual(results.count, 2)

        XCTAssertEqual(results[0].title, "测试影片 1080p")
        XCTAssertEqual(results[0].size, Int64(1.24 * 1024 * 1024 * 1024))
        XCTAssertEqual(results[0].seeds, 34)
        XCTAssertEqual(results[0].magnet.absoluteString,
                       "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=test")
        XCTAssertEqual(results[0].torrentURL?.absoluteString,
                       "https://user-owned.example.local/download/1.torrent")

        // 第二行：无 a.magnet → 行内正则兜底
        XCTAssertEqual(results[1].magnet.absoluteString,
                       "magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01")
        XCTAssertEqual(results[1].size, 856 * 1024 * 1024)
        XCTAssertEqual(results[1].seeds, 12)
    }

    func testMagnetRegexFallbackAndJoin() {
        XCTAssertEqual(BtRuleSearchEngine.firstMagnet(in: "前文 magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x=1 后文"),
                       "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
        XCTAssertNil(BtRuleSearchEngine.firstMagnet(in: "无磁力"))
        XCTAssertEqual(BtRuleSearchEngine.joinURL("/a/b", base: "https://h.example.local/s?q=1"),
                       "https://h.example.local/a/b")
    }

    func testSizeAndCountParsing() {
        XCTAssertEqual(BtRuleSearchEngine.parseSize("1.24 GB"), Int64(1.24 * 1024 * 1024 * 1024))
        XCTAssertEqual(BtRuleSearchEngine.parseSize("856 MB"), 897_581_056)
        XCTAssertEqual(BtRuleSearchEngine.parseSize("700.5 KB"), 717_312)
        XCTAssertEqual(BtRuleSearchEngine.parseSize("123456"), 123_456)
        XCTAssertNil(BtRuleSearchEngine.parseSize("未知"))
        XCTAssertEqual(BtRuleSearchEngine.parseCount("1,234"), 1234)
        XCTAssertEqual(BtRuleSearchEngine.parseCount("12 种子"), 12)
        XCTAssertNil(BtRuleSearchEngine.parseCount("未知"))
    }

    func testSearchURLTemplate() {
        let url1 = BtRuleSearchEngine.searchURL(rule: rule(), keyword: "测试 词", page: 1)
        XCTAssertEqual(url1, "https://user-owned.example.local/search?q=%E6%B5%8B%E8%AF%95%20%E8%AF%8D")
        let url2 = BtRuleSearchEngine.searchURL(rule: rule(), keyword: "abc", page: 3)
        XCTAssertEqual(url2, "https://user-owned.example.local/search?q=abc&page=3")
    }

    // MARK: 网络桩搜索

    func testNetworkSearchEndToEnd() async throws {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "user-owned.example.local")
            return (200, self.fixtureHTML.data(using: .utf8)!)
        }
        let module = SourceModule(
            id: "com.user.bt.demo", name: "示例 BT", version: "1", origin: .bt, kind: .bt,
            hosts: ["user-owned.example.local"], engine: .nativeDeclared,
            btSearch: rule())
        let client = WhitelistNetworkClient(policy: .init(strictWhitelist: false),
                                            session: StubURLProtocol.session())
        let engine = BtRuleSearchEngine(network: client, module: module)
        let results = try await engine.search(keyword: "测试", page: 1)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testMissingRuleRejected() async {
        let module = SourceModule(
            id: "bt.empty", name: "空", version: "1", origin: .bt, kind: .bt,
            hosts: ["h.example.local"], engine: .nativeDeclared)
        let engine = BtRuleSearchEngine(
            network: WhitelistNetworkClient(policy: .init(strictWhitelist: false),
                                            session: StubURLProtocol.session()),
            module: module)
        do {
            _ = try await engine.search(keyword: "x", page: 1)
            XCTFail("缺 search 规则应报错")
        } catch let e as BtRuleSearchEngine.BtRuleError {
            XCTAssertEqual(e.errorDescription, BtRuleSearchEngine.BtRuleError.missingRule.errorDescription)
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    // MARK: 工厂接线

    func testFactoryBtSearchEngine() throws {
        let factory = ModuleEngineFactory(network: WhitelistNetworkClient(policy: .init(strictWhitelist: false)),
                                          modulesRoot: URL(fileURLWithPath: "/tmp"),
                                          bridgeRoot: URL(fileURLWithPath: "/tmp"))
        let bt = SourceModule(id: "bt.a", name: "A", version: "1", origin: .bt, kind: .bt,
                              hosts: ["h.example.local"], engine: .nativeDeclared, btSearch: rule())
        XCTAssertNoThrow(try factory.btSearchEngine(for: bt))

        let noRule = SourceModule(id: "bt.b", name: "B", version: "1", origin: .bt, kind: .bt,
                                  hosts: ["h.example.local"], engine: .nativeDeclared)
        XCTAssertThrowsError(try factory.btSearchEngine(for: noRule))

        let vod = SourceModule(id: "guoapp.c", name: "C", version: "1", origin: .guoapp, kind: .vod,
                               hosts: [], engine: .quickjsSandbox)
        XCTAssertThrowsError(try factory.btSearchEngine(for: vod))
    }
}
