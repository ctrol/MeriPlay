import XCTest
@testable import MeriCore

/// 真实 GuoApp 模块兼容（libvio 样本 manifest + 自写仿 GuoApp main.js）
/// 与 BT 标准模块（docs/module-format.md）校验。
final class GuoAppNativeTests: XCTestCase {

    /// libvio-1.0.1 的 manifest 原文（字段与真实模块一致）
    let libvioManifest = """
    {
      "id": "libvio",
      "name": "LIBVIO",
      "version": "1.0.1",
      "description": "LIBVIO 影视站源，支持电影、剧集、番剧、综艺，域名失效自动从发布页更新",
      "runtime": "js",
      "api": 1,
      "adult": false,
      "hosts": [
        "libvio.to", "*.libvio.to", "libvio.host", "*.libvio.host",
        "libviobd.com", "*.libviobd.com", "libvio.app",
        "libviofabu.com", "libfabu.com", "libviogroup.github.io"
      ],
      "capabilities": ["search"],
      "browserFingerprint": true,
      "baseUrl": "https://www.libvio.to",
      "noHostRotation": false
    }
    """

    func testLibvioManifestParses() throws {
        let manifest = try GuoAppManifestParser.parse(
            libvioManifest.data(using: .utf8)!, hasMainJS: true)
        XCTAssertEqual(manifest.id, "libvio")
        XCTAssertEqual(manifest.api, 1)
        XCTAssertEqual(manifest.runtime, "js")
        XCTAssertEqual(manifest.baseUrl, "https://www.libvio.to")
        XCTAssertEqual(manifest.browserFingerprint, true)
        XCTAssertEqual(manifest.noHostRotation, false)
        XCTAssertEqual(manifest.hosts.count, 10)
        XCTAssertTrue(manifest.isNativeGuoApp)
        XCTAssertEqual(manifest.kind, .vod)
        // capabilities 只声明 search，基础四能力仍具备
        let caps = GuoAppManifestParser.capabilities(of: manifest)
        XCTAssertTrue(caps.names.contains("search"))
        XCTAssertTrue(caps.names.contains("catalogPage"))
        XCTAssertTrue(caps.names.contains("resolveMedia"))
    }

    func testLibvioManifestInstalls() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("guoapp-native-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = ManifestInstaller(modulesRoot: root)
        let module = try installer.installGuoApp(
            manifestData: libvioManifest.data(using: .utf8)!,
            mainJS: Data("module.exports = {};".utf8))
        XCTAssertEqual(module.origin, .guoapp)
        XCTAssertEqual(module.engine, .quickjsSandbox)
        XCTAssertEqual(module.hosts.count, 10)
        // 落盘 manifest 保留 runtime，引擎重载时仍能判定真实契约
        let saved = try Data(contentsOf: root
            .appendingPathComponent("libvio").appendingPathComponent("manifest.json"))
        let reparsed = try GuoAppManifestParser.parse(saved, hasMainJS: true)
        XCTAssertTrue(reparsed.isNativeGuoApp)
    }

    func testWildcardHostsWhitelist() {
        let whitelist = HostsWhitelist(hosts: ["libvio.to", "*.libvio.to", "libviogroup.github.io"])
        XCTAssertTrue(whitelist.allows(host: "libvio.to"))
        XCTAssertTrue(whitelist.allows(host: "www.libvio.to"))
        XCTAssertTrue(whitelist.allows(host: "a.b.libvio.to"))
        XCTAssertTrue(whitelist.allows(host: "libviogroup.github.io"))
        XCTAssertFalse(whitelist.allows(host: "evil-libvio.to"))
        XCTAssertFalse(whitelist.allows(host: "libvio.to.evil.example"))
    }

    func testManifestErrorIsHumanReadable() {
        XCTAssertThrowsError(try GuoAppManifestParser.parse(
            Data("{not json".utf8), hasMainJS: true)) { error in
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("不是合法的 JSON"), text)
            XCTAssertFalse(text.contains("DecodingError"), text)
        }
        XCTAssertThrowsError(try GuoAppManifestParser.parse(
            Data(#"{"name":"x","version":"1","hosts":["a.example"]}"#.utf8),
            hasMainJS: true)) { error in
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("id"), text)
        }
    }

    /// 自写仿 GuoApp main.js：host.fetch/cache/source/dramaId/chapterId/utf8Decode
    /// + catalogPage(page, category)/search(page, query)/detail/resolveMedia(task)
    func testNativeGuoAppModuleEndToEnd() async throws {
        let engine = QuickJSEngine(moduleID: "demo.native")
        let bridge = StaticHostBridge()
        bridge.responses["https://www.example.local/list/1/1"] = "<html>list</html>"
        bridge.responses["https://www.example.local/search/1?q=demo"] = "<html>search</html>"
        engine.installBridge(bridge)

        let mainJS = """
        function makeDrama(sourceId, title) {
          return { id: host.dramaId(sourceId), source: host.source,
                   sourceId: sourceId, title: title,
                   cover: "https://www.example.local/c.jpg", badge: "更新至2集", score: "8.5" };
        }
        module.exports = {
          validCategory: function (category) { return category === "" || category === "1"; },
          categories: function () { return [{id: "1", name: "电影"}]; },
          catalogPage: function (page, category) {
            var resp = host.fetch({ url: "https://www.example.local/list/" + category + "/" + page,
                                    headers: {"User-Agent": "demo"}, timeoutMs: 15000 });
            if (resp.status !== 200) throw new Error("http " + resp.status);
            host.cacheSet("baseUrl", "https://www.example.local", 21600000);
            return { items: [makeDrama("42", "演示片")], hasMore: page < 3 };
          },
          search: function (page, query) {
            var resp = host.fetch({ url: "https://www.example.local/search/" + page + "?q=" + query });
            if (!resp.body) return { items: [], hasMore: false };
            return { items: [makeDrama("43", "搜索片")], hasMore: false };
          },
          detail: function (sourceId) {
            var cached = host.cacheGet("baseUrl");
            var drama = makeDrama(sourceId, "演示片");
            drama.desc = "简介 " + (cached || "");
            drama.onlineDate = "2026";
            drama.tags = ["剧情"];
            drama.totalEpisode = 2;
            return { drama: drama, chapters: [
              { id: host.chapterId(sourceId, "1-1"), source: host.source,
                title: "第1集", currentEpisode: "1",
                videoUrl: "/w/" + sourceId + "-1-1.html" },
              { id: host.chapterId(sourceId, "1-2"), source: host.source,
                title: "第2集", currentEpisode: "2",
                videoUrl: "/w/" + sourceId + "-1-2.html" }
            ]};
          },
          resolveMedia: function (task) {
            var ch = task.chapter || {};
            if (!ch.videoUrl) throw new Error("缺少播放地址");
            var encoded = host.base64Encode("https://cdn.example.local/v.m3u8");
            var url = host.utf8Decode(host.base64Decode(encoded));
            return { url: url, referer: "https://www.example.local/" + ch.videoUrl };
          }
        };
        """
        try engine.loadModule(mainJS: mainJS, manifestJSON: libvioManifest)
        XCTAssertTrue(engine.isNativeGuoApp)

        let categories = try await engine.categories()
        XCTAssertEqual(categories.map { $0.name }, ["电影"])

        let (list, hasMore) = try await engine.catalogPage(category: "1", page: 1)
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(hasMore)
        XCTAssertEqual(list[0].originId, "42")          // sourceId 回查 detail
        XCTAssertEqual(list[0].remark, "更新至2集")
        XCTAssertEqual(list[0].rating ?? 0, 8.5, accuracy: 0.001)
        XCTAssertNotNil(bridge.cache["baseUrl"])        // host.cacheSet 生效

        let results = try await engine.search(keyword: "demo", page: 1)
        XCTAssertEqual(results.first?.title, "搜索片")

        let detail = try await engine.detail(id: list[0].originId)
        XCTAssertEqual(detail.item.title, "演示片")
        XCTAssertTrue((detail.description ?? "").contains("example.local"))
        let episodes = detail.lines["线路1"] ?? []
        XCTAssertEqual(episodes.count, 2)
        XCTAssertTrue(episodes[0].raw.contains("videoUrl"))

        let source = try await engine.resolveMedia(episodeID: episodes[0].raw)
        XCTAssertEqual(source.url.absoluteString, "https://cdn.example.local/v.m3u8")
        XCTAssertEqual(source.headers["Referer"], "https://www.example.local//w/42-1-1.html")
        XCTAssertEqual(source.format, .hls)
    }

    func testNativeFetchErrorCarriesStatus() async throws {
        let engine = QuickJSEngine(moduleID: "demo.err")
        engine.installBridge(StaticHostBridge())   // 无 canned 响应 → bridge 抛错
        let mainJS = """
        module.exports = {
          categories: function () {
            try {
              host.fetch({ url: "https://blocked.example.local/x" });
              return [{id: "ok", name: "不该到这里"}];
            } catch (e) {
              return [{id: "err", name: "status=" + (e.status || 0)}];
            }
          },
          catalogPage: function (page, category) { return {items: [], hasMore: false}; },
          detail: function (sourceId) { return null; },
          resolveMedia: function (task) { return null; }
        };
        """
        try engine.loadModule(mainJS: mainJS, manifestJSON: #"{"runtime":"js"}"#)
        let categories = try await engine.categories()
        XCTAssertEqual(categories.first?.name, "status=0")
    }

    // MARK: - BT 标准模块

    let btStandardManifest = """
    {
      "id": "com.example.bt.library",
      "name": "示例 BT 模块",
      "version": "1.0.0",
      "description": "用户自有站点的磁力搜索规则示例",
      "type": "bt",
      "runtime": "declarative",
      "api": 1,
      "adult": false,
      "hosts": ["bt.example.local", "*.bt.example.local"],
      "capabilities": ["search"],
      "search": {
        "url": "https://bt.example.local/search?q={keyword}",
        "page": "&page={page}",
        "selectors": {"row": ".result", "title": ".title", "size": ".size",
                      "seeds": ".seeds", "magnet": "a.magnet@href"}
      }
    }
    """

    func testBTStandardManifestParsesAndInstalls() throws {
        let manifest = try BtManifestParser.parse(btStandardManifest.data(using: .utf8)!)
        XCTAssertEqual(manifest.type, "bt")
        XCTAssertEqual(manifest.runtime, "declarative")
        XCTAssertEqual(manifest.search.selectors["row"], ".result")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bt-standard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let module = try ManifestInstaller(modulesRoot: root)
            .installBT(manifestData: btStandardManifest.data(using: .utf8)!)
        XCTAssertEqual(module.origin, .bt)
        XCTAssertEqual(module.engine, .nativeDeclared)
        XCTAssertNotNil(module.btSearch)
    }

    func testBTManifestConstraints() {
        // 缺 {keyword}
        let noKeyword = btStandardManifest.replacingOccurrences(
            of: "q={keyword}", with: "q=demo")
        XCTAssertThrowsError(try BtManifestParser.parse(noKeyword.data(using: .utf8)!)) { error in
            XCTAssertTrue(((error as? LocalizedError)?.errorDescription ?? "").contains("{keyword}"))
        }
        // 搜索域名不在白名单
        let badHost = btStandardManifest.replacingOccurrences(
            of: "https://bt.example.local", with: "https://other.example.local")
        XCTAssertThrowsError(try BtManifestParser.parse(badHost.data(using: .utf8)!)) { error in
            XCTAssertTrue(((error as? LocalizedError)?.errorDescription ?? "").contains("白名单"))
        }
        // runtime 不是 declarative
        let badRuntime = btStandardManifest.replacingOccurrences(
            of: "\"declarative\"", with: "\"js\"")
        XCTAssertThrowsError(try BtManifestParser.parse(badRuntime.data(using: .utf8)!))
        // GuoApp 类型走错入口
        let wrongType = btStandardManifest.replacingOccurrences(
            of: "\"type\": \"bt\"", with: "\"type\": \"vod\"")
        XCTAssertThrowsError(try BtManifestParser.parse(wrongType.data(using: .utf8)!))
    }

    func testBTInstallRejectsMainJS() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bt-js-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try ManifestInstaller(modulesRoot: root).installBT(
            manifestData: btStandardManifest.data(using: .utf8)!,
            mainJS: Data("module.exports={};".utf8))) { error in
            XCTAssertTrue(((error as? LocalizedError)?.errorDescription ?? "").contains("不执行 main.js"))
        }
    }

    // MARK: - 启用闪退回归（2026-12-29 真机反馈）

    /// 慢网络桥：host.fetch 阻塞数秒，模拟真实模块域名轮换。
    final class SlowHostBridge: HostBridgeProtocol, @unchecked Sendable {
        var delay: TimeInterval = 2
        var cache: [String: Data] = [:]
        func fetch(url: URL, method: String, headers: [String: String], body: Data?) async throws -> Data {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            return Data("<html>ok</html>".utf8)
        }
        func localStorageGet(key: String) -> String? { nil }
        func localStorageSet(key: String, value: String) {}
        func cacheGet(key: String) -> Data? { cache[key] }
        func cacheSet(key: String, value: Data, ttl: TimeInterval) {
            if ttl <= 0 { cache.removeValue(forKey: key) } else { cache[key] = value }
        }
        func base64Encode(_ input: Data) -> String { input.base64EncodedString() }
        func base64Decode(_ input: String) -> Data? { Data(base64Encoded: input) }
        func sha256Hex(_ input: Data) -> String { SHA256.hex(input) }
        func log(_ message: String) {}
    }

    /// 启用模块时首页双重 reload：第二次 loadModule（同内容）不得在调用线程
    /// 等待正在执行的 catalogPage，否则主线程被 host.fetch 长时间堵住被系统杀。
    func testReloadSameModuleDoesNotBlockCaller() async throws {
        let engine = QuickJSEngine(moduleID: "demo.slow")
        let bridge = SlowHostBridge()
        engine.installBridge(bridge)
        let mainJS = """
        module.exports = {
          categories: function () { return [{id: "1", name: "电影"}]; },
          catalogPage: function (page, category) {
            var resp = host.fetch({ url: "https://www.example.local/list", timeoutMs: 20000 });
            return { items: [{id: host.dramaId("1"), sourceId: "1", title: "片"}], hasMore: false };
          }
        };
        """
        let manifest = #"{"id":"demo.slow","name":"慢模块","version":"1","runtime":"js","api":1,"adult":false,"hosts":["www.example.local"]}"#
        try engine.loadModule(mainJS: mainJS, manifestJSON: manifest)
        let task = Task { try await engine.catalogPage(category: "1", page: 1) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        try engine.loadModule(mainJS: mainJS, manifestJSON: manifest)
        engine.installBridge(bridge)
        let blocked = Date().timeIntervalSince(start)
        XCTAssertLessThan(blocked, 0.5, "同内容 loadModule/installBridge 不应阻塞调用线程")
        let (list, _) = try await task.value
        XCTAssertEqual(list.count, 1)
    }

    /// 网络等待不计入 JS 执行超时：fetch 2s、JS 超时 1s 仍应成功返回。
    func testHostFetchWaitNotCountedAsJSTimeout() async throws {
        var limits = SandboxLimits()
        limits.executionTimeout = 1
        let engine = QuickJSEngine(moduleID: "demo.slow2", limits: limits)
        engine.installBridge(SlowHostBridge())
        try engine.loadModule(mainJS: """
        module.exports = {
          categories: function () { return [{id: "1", name: "电影"}]; },
          catalogPage: function (page, category) {
            host.fetch({ url: "https://www.example.local/list", timeoutMs: 20000 });
            host.fetch({ url: "https://www.example.local/list2", timeoutMs: 20000 });
            return { items: [], hasMore: false };
          }
        };
        """, manifestJSON: #"{"id":"demo.slow2","runtime":"js","api":1,"hosts":["www.example.local"]}"#)
        let (list, _) = try await engine.catalogPage(category: "1", page: 1)
        XCTAssertEqual(list.count, 0)
    }

    /// cacheSet(key, null, 0) 是真实模块的清除写法，不得存成字符串 "null"。
    func testCacheSetNullClears() async throws {
        let engine = QuickJSEngine(moduleID: "demo.cache")
        let bridge = SlowHostBridge()
        bridge.delay = 0
        engine.installBridge(bridge)
        try engine.loadModule(mainJS: """
        module.exports = {
          categories: function () {
            host.cacheSet("k", "v", 60000);
            var before = host.cacheGet("k");
            host.cacheSet("k", null, 0);
            var after = host.cacheGet("k");
            return [{id: String(before), name: String(after)}];
          },
          catalogPage: function (page, category) { return { items: [], hasMore: false }; }
        };
        """, manifestJSON: #"{"id":"demo.cache","runtime":"js","api":1,"hosts":["www.example.local"]}"#)
        let cats = try await engine.categories()
        XCTAssertEqual(cats.first?.id, "v")
        XCTAssertEqual(cats.first?.name, "undefined")
    }

    /// JS 深递归应在专用大栈线程上被 QuickJS 栈上限拦成异常，而不是冲破
    /// GCD 工作线程原生栈 segfault（切换 GuoApp 闪退嫌疑之一）。
    func testDeepRecursionThrowsInsteadOfCrashing() async throws {
        let engine = QuickJSEngine(moduleID: "demo.recursion")
        let bridge = SlowHostBridge()
        bridge.delay = 0
        engine.installBridge(bridge)
        try engine.loadModule(mainJS: """
        function dive(n) { return dive(n + 1) + 1; }
        module.exports = {
          categories: function () { dive(0); return []; },
          catalogPage: function (page, category) { return { items: [], hasMore: false }; }
        };
        """, manifestJSON: #"{"id":"demo.recursion","runtime":"js","api":1,"hosts":["www.example.local"]}"#)
        do {
            _ = try await engine.categories()
            XCTFail("深递归应抛错")
        } catch {
            // 抛错即通过（进程未崩）
        }
        // 引擎仍可用
        let (list, _) = try await engine.catalogPage(category: "1", page: 1)
        XCTAssertEqual(list.count, 0)
    }

    /// bridge 按模块复用：host.cacheSet 的 PoW/域名缓存跨 engine(for:) 保留，
    /// 否则每次 reload 都全量域名轮换 + 重解 PoW。
    func testBridgeCacheSurvivesEngineRecreation() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-reuse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let modulesRoot = root.appendingPathComponent("modules", isDirectory: true)
        let installer = ManifestInstaller(modulesRoot: modulesRoot)
        let mainJS = """
        module.exports = {
          categories: function () {
            var v = host.cacheGet("powCookie");
            if (!v) { host.cacheSet("powCookie", "solved", 600000); v = "set-now"; }
            return [{id: "1", name: String(v)}];
          },
          catalogPage: function (page, category) { return { items: [], hasMore: false }; }
        };
        """
        let module = try installer.installGuoApp(
            manifestData: libvioManifest.data(using: .utf8)!,
            mainJS: Data(mainJS.utf8))
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: modulesRoot,
            bridgeRoot: root.appendingPathComponent("bridges", isDirectory: true))
        let first = try factory.engine(for: module)
        let cats1 = try await first.categories()
        XCTAssertEqual(cats1.first?.name, "set-now")
        // 模拟首页再次 reload：重新 engine(for:) 后缓存仍在
        let second = try factory.engine(for: module)
        let cats2 = try await second.categories()
        XCTAssertEqual(cats2.first?.name, "solved")
    }
}
