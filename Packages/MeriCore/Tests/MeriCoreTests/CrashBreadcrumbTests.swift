import XCTest
@testable import MeriCore

/// 崩溃面包屑 + SourceStore 容错恢复。
final class CrashBreadcrumbTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crumbs-\(UUID().uuidString)", isDirectory: true)
    }

    func testBreadcrumbSessionAndCrashLocation() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let safety = LaunchSafety(directory: dir)
        _ = safety.beginLaunch()
        safety.markLaunchStable()
        // 模拟启用 libvio 时在 eval main.js 崩溃
        safety.breadcrumbs.beginSession(step: "toggle.received", detail: "libvio LIBVIO")
        safety.beginModuleTrial(moduleID: "libvio")
        safety.breadcrumbs.record(step: "enable.preflight.start", detail: "libvio")
        safety.breadcrumbs.record(step: "engine.eval.main.start", detail: "libvio")
        // 新进程启动：应指出嫌疑模块与最后一步
        let relaunched = LaunchSafety(directory: dir)
        let assessment = relaunched.beginLaunch()
        XCTAssertTrue(assessment.crashedLastLaunch)
        XCTAssertEqual(assessment.suspectModuleID, "libvio")
        XCTAssertEqual(assessment.lastBreadcrumb?.step, "engine.eval.main.start")
        XCTAssertEqual(assessment.lastBreadcrumb?.label, "引擎：执行 main.js 顶层代码")
        let text = relaunched.breadcrumbs.diagnosticText(extra: ["test"])
        XCTAssertTrue(text.contains("engine.eval.main.start"))
    }

    func testCompletedSessionNotReportedAsCrashLocation() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let safety = LaunchSafety(directory: dir)
        _ = safety.beginLaunch()
        safety.breadcrumbs.beginSession(step: "toggle.received", detail: "libvio")
        safety.breadcrumbs.record(step: "enable.completed", detail: "libvio")
        XCTAssertTrue(safety.breadcrumbs.sessionCompleted)
        // 之后无关崩溃（未 markLaunchStable）：不展示旧面包屑
        let relaunched = LaunchSafety(directory: dir)
        let assessment = relaunched.beginLaunch()
        XCTAssertTrue(assessment.crashedLastLaunch)
        XCTAssertNil(assessment.lastBreadcrumb)
    }

    func testPreflightRecordsBreadcrumbsInOrder() async throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = ManifestInstaller(modulesRoot: root)
        let manifest = """
        {"id":"healthy","name":"healthy","version":"1.0","runtime":"js","api":1,
         "adult":false,"hosts":["example.com"],"capabilities":["search"]}
        """
        let module = try installer.installGuoApp(
            manifestData: Data(manifest.utf8),
            mainJS: Data("""
            module.exports = {
              categories: function () { return [{id: "1", name: "电影"}]; },
              catalogPage: function (page, category) { return {items: [], hasMore: false}; }
            };
            """.utf8))
        let crumbs = CrashBreadcrumbStore(directory: root)
        crumbs.beginSession(step: "toggle.received", detail: module.id)
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(), modulesRoot: root,
            bridgeRoot: root.appendingPathComponent("bridges"))
        try await factory.preflight(module: module, breadcrumbs: crumbs)
        let steps = crumbs.all().map(\.step)
        XCTAssertEqual(steps.first, "toggle.received")
        XCTAssertEqual(steps.last, "preflight.done")
        for expected in ["preflight.files.loaded", "preflight.bridge.ready",
                         "preflight.engine.init", "engine.load.start",
                         "engine.runtime.create.start", "engine.runtime.create.done",
                         "engine.context.create.start", "engine.context.create.done",
                         "engine.host.register.start", "engine.host.register.done",
                         "engine.eval.bootstrap.start", "engine.eval.main.start",
                         "engine.eval.main.done", "engine.eval.exports.done",
                         "engine.eval.manifest.done", "engine.load.done",
                         "preflight.categories.start", "engine.categories.start",
                         "engine.categories.done", "preflight.categories.done"] {
            XCTAssertTrue(steps.contains(expected), "缺少面包屑 \(expected)，实际 \(steps)")
        }
        // 顺序：runtime 创建在 host 注册之前，eval main 在 categories 之前
        func idx(_ s: String) -> Int { steps.firstIndex(of: s) ?? -1 }
        XCTAssertLessThan(idx("engine.runtime.create.start"), idx("engine.host.register.start"))
        XCTAssertLessThan(idx("engine.eval.main.start"), idx("engine.categories.start"))
    }

    // MARK: - SourceStore 容错恢复

    func testSourceStoreRecoversGoodEntriesAndBacksUp() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 一条完好 FongMi 订阅 + 一条坏数据（origin 未知枚举）
        let json = """
        [
          {"id":"fongmi.abc","name":"小盒子","version":"1.0","origin":"fongmi",
           "kind":"vod","hosts":["example.com"],"adult":false,"enabled":true,
           "available":true,"engine":"nativeDeclared",
           "sites":[{"key":"s1","name":"站1","type":1,"api":"https://example.com/api",
                     "engine":"vod_http","enabled":true}]},
          {"id":"broken","name":"坏","origin":"unknown_origin","engine":"quickjsSandbox"}
        ]
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("modules.json"))
        let store = SourceStore(store: JSONFileStore(directory: dir))
        let fongmi = store.all().filter { $0.origin == .fongmi }
        XCTAssertEqual(fongmi.count, 1, "完好订阅必须恢复，不能整表消失")
        XCTAssertEqual(fongmi.first?.name, "小盒子")
        XCTAssertTrue(fongmi.first?.enabled ?? false)
        XCTAssertNotNil(store.recoveryNotice)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("modules.json.bak").path),
            "损坏原文必须备份")
    }

    func testSourceStoreToleratesMissingNewFields() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 旧版本落盘：缺 adult/api/btSearch 等后来字段
        let json = """
        [{"id":"fongmi.old","name":"旧订阅","origin":"fongmi","engine":"nativeDeclared",
          "enabled":true,"sites":[{"key":"s1","api":"https://example.com"}]}]
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("modules.json"))
        let store = SourceStore(store: JSONFileStore(directory: dir))
        let module = store.module(id: "fongmi.old")
        XCTAssertNotNil(module, "缺新字段的旧订阅不能消失")
        XCTAssertEqual(module?.adult, false)
        XCTAssertEqual(module?.sites?.first?.engine, .vodHTTP)
        XCTAssertNil(store.recoveryNotice)
    }

    func testSourceStoreCorruptFileBackedUpNotSilentlyEmptied() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"not\":\"array\"}".utf8)
            .write(to: dir.appendingPathComponent("modules.json"))
        let store = SourceStore(store: JSONFileStore(directory: dir))
        XCTAssertNotNil(store.recoveryNotice)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("modules.json.bak").path))
        // 本地能力仍在
        XCTAssertNotNil(store.module(id: SourceStore.localModuleID))
    }
}
