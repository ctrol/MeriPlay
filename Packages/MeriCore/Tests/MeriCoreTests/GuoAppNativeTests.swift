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
}
