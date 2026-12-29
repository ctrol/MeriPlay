import XCTest
@testable import MeriCore

/// 测试专用宿主桥： canned 响应 + 内存存储，无真实网络。
final class StaticHostBridge: HostBridgeProtocol, @unchecked Sendable {
    var responses: [String: String] = [:]   // url → 响应文本
    var logs: [String] = []
    var storage: [String: String] = [:]
    var cache: [String: Data] = [:]

    func fetch(url: URL, method: String, headers: [String: String], body: Data?) async throws -> Data {
        guard let response = responses[url.absoluteString] else {
            throw WhitelistError.blockedHost(url.host ?? "?")
        }
        return Data(response.utf8)
    }

    func localStorageGet(key: String) -> String? { storage[key] }
    func localStorageSet(key: String, value: String) { storage[key] = value }
    func cacheGet(key: String) -> Data? { cache[key] }
    func cacheSet(key: String, value: Data, ttl: TimeInterval) { cache[key] = value }
    func base64Encode(_ input: Data) -> String { input.base64EncodedString() }
    func base64Decode(_ input: String) -> Data? { Data(base64Encoded: input) }
    func sha256Hex(_ input: Data) -> String { SHA256.hex(input) }
    func log(_ message: String) { logs.append(message) }
}

/// QuickJS-NG C 桥接（M2-1）验证：模块加载、四能力调用、host.*、沙箱配额。
final class QuickJSEngineTests: XCTestCase {

    func makeEngine(limits: SandboxLimits = SandboxLimits()) -> (QuickJSEngine, StaticHostBridge) {
        let engine = QuickJSEngine(moduleID: "test.module", limits: limits)
        let bridge = StaticHostBridge()
        engine.installBridge(bridge)
        return (engine, bridge)
    }

    let demoMainJS = """
    "use strict";
    var DATA = {
      movie: [{id: "m1", title: "演示影片 A", remark: "更新至 2 集"},
              {id: "m2", title: "演示影片 B"}],
      series: [{id: "s1", title: "演示剧集 C"}]
    };
    function categories() {
      host.log("categories-called");
      return [{id: "movie", name: "电影"}, {id: "series", name: "剧集"}];
    }
    function catalogPage(category, page) {
      return {list: DATA[category] || [], hasMore: page < 2};
    }
    function detail(id) {
      var item = DATA.movie.concat(DATA.series).find(function (it) { return it.id === id; });
      if (!item) return null;
      return {id: item.id, title: item.title, cover: "", desc: "演示条目",
              episodes: [{id: item.id + ":0", name: "第1集"}, {id: item.id + ":1", name: "第2集"}]};
    }
    function resolveMedia(episodeId) {
      host.setLocalStorage("last-episode", episodeId);
      var cached = host.getLocalStorage("last-episode");
      if (cached !== episodeId) return null;
      return {url: "https://api.example.local/demo/media/" + episodeId + ".mp4",
              headers: {"Referer": "https://api.example.local/"}};
    }
    module.exports = {categories: categories, catalogPage: catalogPage, detail: detail, resolveMedia: resolveMedia};
    """

    func testModuleLoadAndFourAbilities() async throws {
        let (engine, bridge) = makeEngine()
        try engine.loadModule(mainJS: demoMainJS, manifestJSON: "{}")

        let categories = try await engine.categories()
        XCTAssertEqual(categories.map { $0.id }, ["movie", "series"])
        XCTAssertTrue(bridge.logs.contains("categories-called"))

        let (list, hasMore) = try await engine.catalogPage(category: "movie", page: 1)
        XCTAssertEqual(list.count, 2)
        XCTAssertTrue(hasMore)   // page 1 < 2
        XCTAssertEqual(list[0].title, "演示影片 A")
        XCTAssertTrue(list[0].id.hasPrefix("test.module::m1"))

        let detail = try await engine.detail(id: "m1")
        XCTAssertEqual(detail.item.title, "演示影片 A")
        XCTAssertEqual(detail.lines["线路1"]?.count, 2)
        XCTAssertEqual(detail.lines["线路1"]?.first?.raw, "m1:0")

        let source = try await engine.resolveMedia(episodeID: "m1:0")
        XCTAssertEqual(source.url.absoluteString, "https://api.example.local/demo/media/m1:0.mp4")
        XCTAssertEqual(source.headers["Referer"], "https://api.example.local/")
        XCTAssertEqual(source.format, .mp4)
        XCTAssertEqual(bridge.storage["last-episode"], "m1:0")   // host.set/getLocalStorage 生效
    }

    func testHostGetJSONThroughBridge() async throws {
        let (engine, bridge) = makeEngine()
        bridge.responses["https://api.example.local/data"] =
            #"{"code": 0, "list": [{"id": "x1", "title": "来自桥接"}]}"#
        let mainJS = """
        module.exports = {
          categories: function () {
            var res = host.getJson("https://api.example.local/data");
            return [{id: res.list[0].id, name: res.list[0].title}];
          },
          catalogPage: function (c, p) { return {list: [], hasMore: false}; },
          detail: function (id) { return null; },
          resolveMedia: function (e) { return null; }
        };
        """
        try engine.loadModule(mainJS: mainJS, manifestJSON: "{}")
        let categories = try await engine.categories()
        XCTAssertEqual(categories.count, 1)
        XCTAssertEqual(categories[0].name, "来自桥接")
    }

    func testHostBase64AndSHA256() throws {
        let (engine, bridge) = makeEngine()
        try engine.loadModule(mainJS: "module.exports = {};", manifestJSON: "{}")
        try engine.evaluate(
            "host.setLocalStorage('r1', host.base64Encode('MeriPlay'));" +
            "host.setLocalStorage('r2', host.base64Decode('TWVyaVBsYXk='));" +
            "host.setLocalStorage('r3', host.sha256('abc'));")
        XCTAssertEqual(bridge.storage["r1"], "TWVyaVBsYXk=")
        XCTAssertEqual(bridge.storage["r2"], "MeriPlay")
        XCTAssertEqual(bridge.storage["r3"], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testExecutionTimeoutInterrupts() throws {
        var limits = SandboxLimits()
        limits.executionTimeout = 0.3
        let (engine, _) = makeEngine(limits: limits)
        try engine.loadModule(mainJS: "module.exports = {};", manifestJSON: "{}")
        XCTAssertThrowsError(try engine.evaluate("while(true){}")) { error in
            guard case let SandboxError.scriptFailure(message) = error else {
                return XCTFail("应为 scriptFailure，实际 \(error)")
            }
            XCTAssertTrue(message.lowercased().contains("interrupt"),
                          "中断异常应含 interrupted：\(message)")
        }
    }

    func testMemoryLimitTriggersException() throws {
        let (engine, _) = makeEngine()   // 默认 16 MB
        try engine.loadModule(mainJS: "module.exports = {};", manifestJSON: "{}")
        XCTAssertThrowsError(try engine.evaluate(
            "(function(){var a=new Uint8Array(32*1024*1024);a[0]=1;return a.length;})()")) { error in
            guard case SandboxError.scriptFailure = error else {
                return XCTFail("应为 scriptFailure（内存超限异常）")
            }
        }
    }

    func testScriptErrorPropagation() throws {
        let (engine, _) = makeEngine()
        XCTAssertThrowsError(try engine.evaluate("notDefinedFunction();")) { error in
            guard case SandboxError.scriptFailure = error else {
                return XCTFail("应为 scriptFailure")
            }
        }
    }

    func testMissingExportDetected() async {
        let (engine, _) = makeEngine()
        do {
            try engine.loadModule(mainJS: "module.exports = {};", manifestJSON: "{}")
            _ = try await engine.categories()
            XCTFail("应抛 invalidExport")
        } catch SandboxError.invalidExport {
            // 预期
        } catch {
            XCTFail("意外错误类型：\(error)")
        }
    }

    func testContextPoolHoldsEngines() throws {
        let pool = QuickJSContextPool()
        let engine = try pool.acquire(moduleID: "pool.test") { QuickJSEngine(moduleID: $0) }
        try engine.loadModule(mainJS: "module.exports = {categories: function(){return [];}};", manifestJSON: "{}")
        XCTAssertEqual(pool.activeCount(), 1)
        pool.destroy(moduleID: "pool.test")
        XCTAssertEqual(pool.activeCount(), 0)
    }

    func testDestroyIsIdempotent() throws {
        let (engine, _) = makeEngine()
        try engine.loadModule(mainJS: "module.exports = {};", manifestJSON: "{}")
        engine.destroy()
        engine.destroy()   // 不应崩溃
        XCTAssertThrowsError(try engine.evaluate("1+1")) { error in
            guard case SandboxError.scriptFailure = error else {
                return XCTFail("销毁后应拒绝执行")
            }
        }
    }

    /// 回归：deinit 触发 destroy 时异步释放闭包不得强引用 self。
    /// 旧实现闭包捕获 self 会复活正在析构的对象，JS 线程执行
    /// 释放时访问已释放内存 → segfault（本地已复现）。
    func testEngineDeinitDoesNotCrash() async throws {
        for _ in 0..<20 {
            var engine: QuickJSEngine? = QuickJSEngine(moduleID: "deinit.test")
            engine?.installBridge(StaticHostBridge())
            try engine?.loadModule(
                mainJS: "module.exports = {categories: function(){return [{id:'1',name:'电影'}];}};",
                manifestJSON: "{}")
            _ = try await engine?.categories()
            engine = nil   // deinit → destroy → JS 线程异步释放
        }
        // 给 JS 线程时间执行排队的释放闭包
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    // MARK: - 模块工厂（安装器 → 引擎全链路）

    func testFactoryCreatesQuickJSEngineFromInstalledModule() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("factory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let installer = ManifestInstaller(modulesRoot: root)
        let manifest = """
        {"schema": "meriplay/v1", "id": "com.demo.factory.module", "name": "工厂演示",
         "version": "1.0", "type": "vod", "api": 2, "adult": false,
         "hosts": ["api.example.local"]}
        """
        let mainJS = """
        module.exports = {
          categories: function(){ return [{id: "all", name: "全部"}]; },
          catalogPage: function(c, p){ return {list: [{id: "e1", title: "工厂条目", remark: "1"}], hasMore: false}; },
          detail: function(id){ return null; },
          resolveMedia: function(e){ return null; }
        };
        """
        let module = try installer.installGuoApp(
            manifestData: manifest.data(using: .utf8)!,
            mainJS: mainJS.data(using: .utf8)!)
        XCTAssertEqual(module.engine, .quickjsSandbox)

        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: root,
            bridgeRoot: root.appendingPathComponent("bridges", isDirectory: true))
        let engine = try factory.engine(for: module)

        let categories = try await engine.categories()
        XCTAssertEqual(categories.map { $0.name }, ["全部"])
        let (list, hasMore) = try await engine.catalogPage(category: "all", page: 1)
        XCTAssertEqual(list.count, 1)
        XCTAssertFalse(hasMore)
        XCTAssertEqual(list[0].remark, "1")
        XCTAssertTrue(list[0].id.hasPrefix("com.demo.factory.module::e1"))

        factory.destroyContext(moduleID: module.id)
    }

    func testFactoryRejectsBuiltinAndCloudBridge() throws {
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: FileManager.default.temporaryDirectory,
            bridgeRoot: FileManager.default.temporaryDirectory)
        let builtin = SourceModule(id: "local", name: "本地能力", version: "1",
                                   origin: .local, kind: .bt, engine: .builtin)
        XCTAssertThrowsError(try factory.engine(for: builtin)) { error in
            XCTAssertEqual(error as? ModuleEngineFactory.EngineError, .builtinModule)
        }
        let cloud = SourceModule(id: "c1", name: "云桥", version: "1",
                                 origin: .fongmi, kind: .vod, engine: .cloudBridge)
        XCTAssertThrowsError(try factory.engine(for: cloud)) { error in
            // M2-5：云桥未配置时明确报错（不再抛 unsupported）
            XCTAssertEqual(error as? ModuleEngineFactory.EngineError, .bridgeNotConfigured("c1"))
        }
    }

    func testFactoryReportsNotInstalled() throws {
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: FileManager.default.temporaryDirectory
                .appendingPathComponent("empty-\(UUID().uuidString)", isDirectory: true),
            bridgeRoot: FileManager.default.temporaryDirectory)
        let missing = SourceModule(id: "ghost.module", name: "幽灵", version: "1",
                                   origin: .guoapp, kind: .vod, engine: .quickjsSandbox)
        XCTAssertThrowsError(try factory.engine(for: missing)) { error in
            XCTAssertEqual(error as? ModuleEngineFactory.EngineError, .notInstalled("ghost.module"))
        }
    }
}
