import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MeriCore

/// URLProtocol 桩：离线模拟云桥服务端。
final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        handler = nil
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// M2-5 云桥客户端：安全策略、契约消费、鉴权与工厂分流。
final class CloudBridgeTests: XCTestCase {

    func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    func makeEngine(base: String = "https://bridge.example.local") -> CloudBridgeEngine {
        let site = FongMiSite(key: "csp_demo", name: "桥接站", type: 3,
                              api: "csp_demo", engine: .needCloudBridge, enabled: true)
        let client = WhitelistNetworkClient(policy: .init(strictWhitelist: false), session: makeSession())
        return CloudBridgeEngine(
            site: site, moduleID: "fongmi.demo",
            config: CloudBridgeConfig(serverURL: base, token: "tok-123"),
            network: client)
    }

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    // MARK: - 安全策略

    func testPrivateHostDetection() {
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("127.0.0.1"))
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("localhost"))
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("192.168.1.10"))
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("10.0.0.2"))
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("172.20.1.1"))
        XCTAssertTrue(CloudBridgeEngine.isPrivateHost("bridge.local"))
        XCTAssertFalse(CloudBridgeEngine.isPrivateHost("172.33.1.1"))
        XCTAssertFalse(CloudBridgeEngine.isPrivateHost("bridge.evil.org"))
        XCTAssertFalse(CloudBridgeEngine.isPrivateHost("10.evil.org"))
    }

    func testInsecurePublicHTTPRejected() {
        let engine = makeEngine(base: "http://bridge.evil.org")
        XCTAssertThrowsError(try engine.validateServerURL()) { error in
            guard case CloudBridgeError.insecureServerURL = error else {
                return XCTFail("应为 insecureServerURL，实际 \(error)")
            }
        }
    }

    func testLoopbackHTTPAllowed() throws {
        let engine = makeEngine(base: "http://127.0.0.1:8787")
        XCTAssertNoThrow(try engine.validateServerURL())
    }

    // MARK: - 契约消费（离线桩）

    func testPingContract() async throws {
        let engine = makeEngine()
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-123")
            return (200, #"{"code":1}"#.data(using: .utf8)!)
        }
        try await engine.ping()
    }

    func testPingBadCode() async {
        let engine = makeEngine()
        StubURLProtocol.handler = { _ in (200, #"{"code":0}"#.data(using: .utf8)!) }
        do {
            try await engine.ping()
            XCTFail("应抛 badResponse")
        } catch CloudBridgeError.badResponse {
            // 预期
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    func testFullSiteContract() async throws {
        let engine = makeEngine()
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            let body = request.httpBodyStream.map { stream -> Data in
                stream.open()
                defer { stream.close() }
                var data = Data()
                let size = 4096
                let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
                defer { buf.deallocate() }
                while stream.hasBytesAvailable {
                    let n = stream.read(buf, maxLength: size)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                return data
            } ?? request.httpBody ?? Data()
            let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

            if path.hasSuffix("/home") {
                return (200, """
                {"code":1,"class":[{"type_id":"mv","type_name":"电影"}],
                 "filters":{"mv":[{"key":"地区","name":"地区","value":[{"n":"全部","v":""},{"n":"大陆","v":"大陆"}]}]}}
                """.data(using: .utf8)!)
            }
            if path.hasSuffix("/category") {
                XCTAssertEqual(payload["tid"] as? String, "mv")
                XCTAssertEqual(payload["pg"] as? Int, 1)
                return (200, #"{"code":1,"list":[{"vod_id":"m1","vod_name":"桥接影片","vod_remarks":"4K"}],"pagecount":5}"#.data(using: .utf8)!)
            }
            if path.hasSuffix("/detail") {
                XCTAssertEqual(payload["id"] as? String, "m1")
                return (200, """
                {"code":1,"list":[{"vod_id":"m1","vod_name":"桥接影片","vod_play_from":"桥线路",
                 "vod_play_url":"正片$https://v.demo.example.local/m1.m3u8"}]}
                """.data(using: .utf8)!)
            }
            if path.hasSuffix("/player") {
                XCTAssertEqual(payload["flag"] as? String, "桥线路")
                XCTAssertEqual(payload["id"] as? String, "https://v.demo.example.local/m1.m3u8")
                return (200, #"{"code":1,"parse":0,"url":"https://v.demo.example.local/m1.m3u8","header":{"User-Agent":"MeriPlay/1.0"}}"#.data(using: .utf8)!)
            }
            if path.hasSuffix("/search") {
                XCTAssertEqual(payload["wd"] as? String, "演示")
                return (200, #"{"code":1,"list":[{"vod_id":"m1","vod_name":"搜索结果"}]}"#.data(using: .utf8)!)
            }
            return (404, Data())
        }

        let categories = try await engine.categories()
        XCTAssertEqual(categories.map { $0.id }, ["mv"])
        XCTAssertEqual(categories[0].filters["地区"], ["全部", "大陆"])

        let (list, hasMore) = try await engine.catalogPage(category: "mv", page: 1)
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(hasMore)
        XCTAssertEqual(list[0].originId, "csp_demo:m1")

        let detail = try await engine.detail(id: "csp_demo:m1")
        XCTAssertEqual(detail.item.title, "桥接影片")
        XCTAssertEqual(detail.lines["桥线路"]?.first?.raw, "桥线路@https://v.demo.example.local/m1.m3u8")

        let source = try await engine.resolveMedia(episodeID: "桥线路@https://v.demo.example.local/m1.m3u8")
        XCTAssertEqual(source.url.absoluteString, "https://v.demo.example.local/m1.m3u8")
        XCTAssertEqual(source.headers["User-Agent"], "MeriPlay/1.0")
        XCTAssertEqual(source.format, .hls)

        let results = try await engine.search(keyword: "演示", page: 1)
        XCTAssertEqual(results.first?.title, "搜索结果")
    }

    func testServerErrorCodeSurfaced() async {
        let engine = makeEngine()
        StubURLProtocol.handler = { _ in
            (200, #"{"code":404,"msg":"站点不存在"}"#.data(using: .utf8)!)
        }
        do {
            _ = try await engine.catalogPage(category: "x", page: 1)
            XCTFail("应抛 serverCode")
        } catch let CloudBridgeError.serverCode(code, msg) {
            XCTAssertEqual(code, 404)
            XCTAssertEqual(msg, "站点不存在")
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    func testHTTPErrorSurfaced() async {
        let engine = makeEngine()
        StubURLProtocol.handler = { _ in (502, Data()) }
        do {
            _ = try await engine.catalogPage(category: "x", page: 1)
            XCTFail("应抛 httpError")
        } catch CloudBridgeError.httpError(let code) {
            XCTAssertEqual(code, 502)
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    // MARK: - 工厂分流

    func testFactoryRequiresBridgeConfig() {
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: FileManager.default.temporaryDirectory,
            bridgeRoot: FileManager.default.temporaryDirectory)
        let cloud = SourceModule(id: "fongmi.x", name: "订阅", version: "1",
                                 origin: .fongmi, kind: .vod, engine: .cloudBridge,
                                 sites: [FongMiSite(key: "csp_a", name: "JAR 站", type: 3,
                                                    api: "csp_a", engine: .needCloudBridge, enabled: true)])
        XCTAssertThrowsError(try factory.engine(for: cloud)) { error in
            XCTAssertEqual(error as? ModuleEngineFactory.EngineError, .bridgeNotConfigured("csp_a"))
        }
    }

    func testFactoryCreatesCloudBridgeEngineWhenConfigured() throws {
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: FileManager.default.temporaryDirectory,
            bridgeRoot: FileManager.default.temporaryDirectory,
            cloudBridgeConfig: CloudBridgeConfig(serverURL: "https://bridge.example.local", token: "t"))
        let site = FongMiSite(key: "csp_b", name: "JAR 站", type: 3,
                              api: "csp_b", engine: .needCloudBridge, enabled: true)
        let module = SourceModule(id: "fongmi.y", name: "订阅", version: "1",
                                  origin: .fongmi, kind: .vod, engine: .cloudBridge, sites: [site])
        let engine = try factory.engine(for: module)
        let bridgeEngine = try XCTUnwrap(engine as? CloudBridgeEngine)
        XCTAssertEqual(bridgeEngine.siteKey, "csp_b")
        XCTAssertEqual(bridgeEngine.config.token, "t")
    }
}
