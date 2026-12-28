import XCTest
@testable import MeriCore

final class NetworkAndSandboxTests: XCTestCase {

    // MARK: - 白名单

    func testWhitelistExactAndSubdomain() {
        let wl = HostsWhitelist(hosts: ["api.example.org", "cdn.example.org"])
        XCTAssertTrue(wl.allows(host: "api.example.org"))
        XCTAssertTrue(wl.allows(host: "API.Example.ORG:443"))
        XCTAssertTrue(wl.allows(host: "v2.api.example.org"))   // 子域
        XCTAssertFalse(wl.allows(host: "evil.example.org"))    // 非子域后缀
        XCTAssertFalse(wl.allows(host: "example.org"))         // 白名单是叶子域名本身
        XCTAssertFalse(wl.allows(host: ""))
    }

    func testWhitelistURLCheck() {
        let wl = HostsWhitelist(hosts: ["api.example.org"])
        let ok = URL(string: "https://api.example.org/v1/list")!
        let bad = URL(string: "https://api.evil.org/v1")!
        let ftp = URL(string: "ftp://api.example.org/x")!
        XCTAssertTrue(try! wl.check(url: ok).get() == ok)
        XCTAssertNil(try? wl.check(url: bad).get())
        XCTAssertEqual(wl.check(url: ftp).mapError { $0 }, .failure(.blockedScheme("ftp")))
    }

    // MARK: - 网络客户端（离线：仅验证请求构建与拦截）

    func testClientBlocksOutOfWhitelist() throws {
        let client = WhitelistNetworkClient()
        let wl = HostsWhitelist(hosts: ["api.example.org"])
        let ok = try client.makeRequest(
            url: URL(string: "https://api.example.org/v1")!, whitelist: wl)
        XCTAssertEqual(ok.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("MeriPlay/"), true)
        XCTAssertThrowsError(try client.makeRequest(
            url: URL(string: "https://api.evil.org/v1")!, whitelist: wl))
        XCTAssertEqual(client.log.blockedCount(), 1)
    }

    // MARK: - 磁力解析

    func testMagnetHex() throws {
        let m = try MagnetParser.parse(
            "magnet:?xt=urn:btih:0123456789ABCDEF0123456789ABCDEF01234567&dn=Test%20Movie&tr=https%3A%2F%2Ft.example.org%2Fannounce")
        XCTAssertEqual(m.infoHash, "0123456789abcdef0123456789abcdef01234567")
        XCTAssertEqual(m.displayName, "Test Movie")
        XCTAssertEqual(m.trackers.count, 1)
    }

    func testMagnetBase32() throws {
        // Base32(btih 20 bytes) 长度 32
        let magnet = try MagnetParser.parse(
            "magnet:?xt=urn:btih:ABCDEFGHIJKLMNOPQRSTUVWXYZ234567&dn=x")
        XCTAssertNotNil(magnet)
        XCTAssertTrue(magnet.isBase32)
        XCTAssertEqual(magnet.infoHash.count, 40)
    }

    func testMagnetErrors() {
        XCTAssertThrowsError(try MagnetParser.parse("http://not-magnet"))
        XCTAssertThrowsError(try MagnetParser.parse("magnet:?dn=only-name"))
    }

    // MARK: - 引擎调度

    func testEngineAutoRules() {
        func source(_ format: MediaFormat) -> MediaSource {
            MediaSource(url: URL(string: "https://a.example.org/v")!, format: format)
        }
        XCTAssertEqual(EngineScheduler.resolve(for: source(.hls), preference: .auto), .avplayer)
        XCTAssertEqual(EngineScheduler.resolve(for: source(.mp4), preference: .auto), .avplayer)
        XCTAssertEqual(EngineScheduler.resolve(for: source(.mkv), preference: .auto), .vlckit)
        XCTAssertEqual(EngineScheduler.resolve(for: source(.rtmp), preference: .auto), .vlckit)
        XCTAssertEqual(EngineScheduler.resolve(for: source(.mkv), preference: .system), .avplayer)
        XCTAssertEqual(EngineScheduler.resolve(for: source(.mp4), preference: .compatible), .vlckit)
        XCTAssertEqual(EngineScheduler.fallback(for: .avplayer), .vlckit)
    }

    // MARK: - 沙箱池

    final class FakeRuntime: QuickJSRuntime {
        let moduleID: String
        var destroyed = false
        init(moduleID: String) { self.moduleID = moduleID }
        func evaluate(_ script: String) throws {}
        func installBridge(_ bridge: HostBridgeProtocol) {}
        func loadModule(mainJS: String, manifestJSON: String) throws {}
        func destroy() { destroyed = true }
    }

    func testContextPoolFIFO() throws {
        let pool = QuickJSContextPool()
        var runtimes: [FakeRuntime] = []
        for i in 0..<6 {
            let rt = try pool.acquire(moduleID: "m\(i)") { FakeRuntime(moduleID: $0) } as! FakeRuntime
            runtimes.append(rt)
        }
        XCTAssertEqual(pool.activeCount(), 6)
        // 第 7 个触发 FIFO 淘汰 m0
        _ = try pool.acquire(moduleID: "m6") { FakeRuntime(moduleID: $0) }
        XCTAssertEqual(pool.activeCount(), 6)
        XCTAssertTrue(runtimes[0].destroyed)
        XCTAssertFalse(runtimes[1].destroyed)
        // 命中缓存
        let same = try pool.acquire(moduleID: "m3") { FakeRuntime(moduleID: $0) } as! FakeRuntime
        XCTAssertTrue(same === runtimes[3])
    }

    // MARK: - 能力分发

    func testGuoAppCapabilities() throws {
        let manifest = try GuoAppManifestParser.parse(guoManifestJSON().data(using: .utf8)!, hasMainJS: true)
        XCTAssertEqual(GuoAppManifestParser.capabilities(of: manifest).names.count, 4)
    }

    func testGuoAppUnsupportedAPI() {
        let text = guoManifestJSON().replacingOccurrences(of: "\"api\": 2", with: "\"api\": 3")
        XCTAssertThrowsError(try GuoAppManifestParser.parse(text.data(using: .utf8)!, hasMainJS: true)) { error in
            XCTAssertEqual(error as? ManifestError, .unsupportedAPI(3))
        }
    }

    // MARK: - SourceStore

    func testSourceStorePersistenceAndToggle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SourceStore(store: JSONFileStore(directory: dir))

        // 本地能力常驻
        XCTAssertEqual(store.module(id: "local")?.origin, .local)
        let counts = store.counts()
        XCTAssertEqual(counts[.local]?.total, 1)

        let module = SourceModule(id: "m1", name: "测试", version: "1", origin: .guoapp, kind: .vod,
                                  hosts: ["a.example.org"], engine: .quickjsSandbox)
        store.upsert(module)
        store.setEnabled(true, moduleID: "m1")
        XCTAssertTrue(store.module(id: "m1")!.enabled)

        // 不可用模块禁止启用
        var broken = module
        broken.available = false
        store.upsert(broken)
        XCTAssertFalse(store.module(id: "m1")!.enabled)

        // 重载持久化
        let reloaded = SourceStore(store: JSONFileStore(directory: dir))
        XCTAssertEqual(reloaded.module(id: "m1")?.name, "测试")
    }

    func guoManifestJSON() -> String {
        """
        {"schema": "meriplay/v1", "id": "m", "name": "n", "version": "1", "type": "vod",
         "api": 2, "adult": false, "hosts": ["a.example.org"],
         "capabilities": ["categories", "catalogPage", "detail", "resolveMedia"]}
        """
    }
}
