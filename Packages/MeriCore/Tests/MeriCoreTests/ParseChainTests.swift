import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MeriCore

/// M3-1 云解析链：JX JSON 直链 / Base64 / 嗅探计划 / 全失败浮出 / 工厂接线。
final class ParseChainTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    func makeClient() -> WhitelistNetworkClient {
        WhitelistNetworkClient(policy: .init(strictWhitelist: false),
                               session: StubURLProtocol.session())
    }

    func parse(_ name: String, type: Int, url: String) -> FongMiParse {
        FongMiParse(name: name, type: type, url: url, ext: nil)
    }

    // MARK: 地址拼接与工具

    func testJXRequestURLBuilding() {
        XCTAssertEqual(ParseChainEngine.jxRequestURL("https://jx.example.local/api?key=1&url=", pageURL: "https://page.example.local/v/1"),
                       "https://jx.example.local/api?key=1&url=https://page.example.local/v/1")
        XCTAssertEqual(ParseChainEngine.jxRequestURL("https://jx.example.local/api.php", pageURL: "https://p.example.local/a"),
                       "https://jx.example.local/api.php?url=https://p.example.local/a")
        XCTAssertEqual(ParseChainEngine.jxRequestURL("https://jx.example.local/api.php?kw=", pageURL: "https://p.example.local/a"),
                       "https://jx.example.local/api.php?kw=https://p.example.local/a")
    }

    func testBase64DecodeVariants() {
        let original = "https://cdn.example.local/v.m3u8?t=1"
        let std = Data(original.utf8).base64EncodedString()
        XCTAssertEqual(ParseChainEngine.base64Decoded(std), original)
        // URL-safe + 无填充
        let urlSafe = std.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(ParseChainEngine.base64Decoded(urlSafe), original)
        XCTAssertNil(ParseChainEngine.base64Decoded("!!非base64!!"))
    }

    // MARK: JSON 直链（type 1）

    func testJSONParseDirectURL() async throws {
        StubURLProtocol.handler = { _ in
            (200, #"{"code":1,"url":"https://cdn.example.local/v.m3u8","header":{"Referer":"https://jx.example.local"}}"#.data(using: .utf8)!)
        }
        let chain = ParseChainEngine(network: makeClient(), parses: [parse("云解析A", type: 1, url: "https://jx.example.local/api?url=")])
        let outcome = try await chain.resolve(pageURL: "https://site.example.local/play/1")
        guard case .direct(let source) = outcome else {
            return XCTFail("应为直链")
        }
        XCTAssertEqual(source.url.absoluteString, "https://cdn.example.local/v.m3u8")
        XCTAssertEqual(source.format, .hls)
        XCTAssertEqual(source.headers["Referer"], "https://jx.example.local")
        XCTAssertEqual(source.parserName, "云解析A")
        XCTAssertFalse(source.needsParse)
    }

    func testJSONParseURLEncoded() async throws {
        let target = "https://cdn.example.local/video.mp4"
        let encoded = Data(target.utf8).base64EncodedString()
        StubURLProtocol.handler = { _ in
            (200, #"{"url_enc":"\#(encoded)"}"#.data(using: .utf8)!)
        }
        let chain = ParseChainEngine(network: makeClient(), parses: [parse("B64", type: 1, url: "https://jx.example.local/?url=")])
        guard case .direct(let source) = try await chain.resolve(pageURL: "https://site.example.local/p") else {
            return XCTFail("应为直链")
        }
        XCTAssertEqual(source.url.absoluteString, target)
        XCTAssertEqual(source.format, .mp4)
    }

    func testJSONParseDataNestedAndHeaderPassthrough() async throws {
        StubURLProtocol.handler = { _ in
            (200, #"{"data":{"url":"https://cdn.example.local/x.flv"}}"#.data(using: .utf8)!)
        }
        let chain = ParseChainEngine(network: makeClient(), parses: [parse("N", type: 1, url: "https://jx.example.local/?url=")])
        guard case .direct(let source) = try await chain.resolve(
            pageURL: "https://site.example.local/p", pageHeaders: ["UA": "MeriPlay/1.2"]) else {
            return XCTFail("应为直链")
        }
        XCTAssertEqual(source.format, .flv)
        XCTAssertEqual(source.headers["UA"], "MeriPlay/1.2")
    }

    // MARK: 嗅探计划（type 0 / 2 回退）

    func testSniffPlanTypeZero() async throws {
        let chain = ParseChainEngine(network: makeClient(), parses: [parse("嗅探A", type: 0, url: "https://jx.example.local/sniff?url=")],
                                     extraHosts: ["site.example.local"])
        let outcome = try await chain.resolve(pageURL: "https://site.example.local/play/2")
        guard case .needsSniff(let plan) = outcome else {
            return XCTFail("应为嗅探计划")
        }
        XCTAssertEqual(plan.parseName, "嗅探A")
        XCTAssertEqual(plan.loadURL.absoluteString, "https://jx.example.local/sniff?url=https://site.example.local/play/2")
        XCTAssertTrue(plan.patterns.contains(".m3u8"))
        XCTAssertTrue(plan.allowedHosts.contains("site.example.local"))
        XCTAssertTrue(plan.matches("https://cdn.example.local/abc.m3u8?key=1"))
        XCTAssertFalse(plan.matches("https://cdn.example.local/page.html"))
    }

    func testTypeTwoFallsBackToSniff() async throws {
        StubURLProtocol.handler = { _ in (200, #"{"code":1,"url":""}"#.data(using: .utf8)!) }
        let chain = ParseChainEngine(network: makeClient(), parses: [parse("扩展A", type: 2, url: "https://jx.example.local/x?url=")])
        let outcome = try await chain.resolve(pageURL: "https://site.example.local/p")
        guard case .needsSniff(let plan) = outcome else {
            return XCTFail("type 2 JSON 失败应转嗅探")
        }
        XCTAssertEqual(plan.parseName, "扩展A")
    }

    // MARK: 失败浮出

    func testAllParsesFailedSurfaced() async {
        StubURLProtocol.handler = { _ in (200, #"{"url":"not-a-link"}"#.data(using: .utf8)!) }
        let chain = ParseChainEngine(network: makeClient(), parses: [
            parse("A", type: 1, url: "https://jx.example.local/a?url="),
            parse("B", type: 1, url: "https://jx.example.local/b?url=")
        ])
        do {
            _ = try await chain.resolve(pageURL: "https://site.example.local/p")
            XCTFail("应抛 allFailed")
        } catch let error as ParseChainEngine.ParseChainError {
            guard case .allFailed(let reasons) = error else { return XCTFail("错误类型不符") }
            XCTAssertEqual(reasons.count, 2)
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    func testEmptyParsesAndInvalidPageURL() async {
        let chain = ParseChainEngine(network: makeClient(), parses: [])
        do {
            _ = try await chain.resolve(pageURL: "https://site.example.local/p")
            XCTFail("应抛 emptyParses")
        } catch { /* 预期 */ }

        let chain2 = ParseChainEngine(network: makeClient(), parses: [parse("A", type: 1, url: "https://jx.example.local/?url=")])
        do {
            _ = try await chain2.resolve(pageURL: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
            XCTFail("非 http 播放页应拒绝")
        } catch { /* 预期 */ }
    }

    // MARK: 工厂接线

    func testFactoryParseChain() throws {
        let withParses = SourceModule(
            id: "fongmi.p", name: "P", version: "1", origin: .fongmi, kind: .vod,
            hosts: ["site.example.local"], engine: .nativeDeclared,
            sites: [], parses: [parse("A", type: 1, url: "https://jx.example.local/?url=")])
        let chain = try ModuleEngineFactory(network: makeClient(), modulesRoot: URL(fileURLWithPath: "/tmp"),
                                            bridgeRoot: URL(fileURLWithPath: "/tmp")).parseChain(for: withParses)
        XCTAssertNotNil(chain)

        let withoutParses = SourceModule(
            id: "fongmi.q", name: "Q", version: "1", origin: .fongmi, kind: .vod,
            hosts: [], engine: .nativeDeclared, sites: [])
        XCTAssertNil(ModuleEngineFactory(network: makeClient(), modulesRoot: URL(fileURLWithPath: "/tmp"),
                                         bridgeRoot: URL(fileURLWithPath: "/tmp")).parseChain(for: withoutParses))
    }
}

extension StubURLProtocol {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }
}
