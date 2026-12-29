import XCTest
@testable import MeriCore

/// 崩溃循环止血：启动标记 + 模块试运行标记的生命周期。
final class LaunchSafetyTests: XCTestCase {

    private func makeSafety() -> (LaunchSafety, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("launch-safety-\(UUID().uuidString)", isDirectory: true)
        return (LaunchSafety(directory: dir), dir)
    }

    func testCleanLaunchThenStable() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = safety.beginLaunch()
        XCTAssertFalse(first.crashedLastLaunch)
        XCTAssertNil(first.suspectModuleID)
        safety.markLaunchStable()
        // 稳定后下次启动不应误报崩溃
        let second = safety.beginLaunch()
        XCTAssertFalse(second.crashedLastLaunch)
        safety.markLaunchStable()
    }

    func testCrashDuringStartupDetected() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = safety.beginLaunch()
        // 模拟崩溃：未 markLaunchStable 就再次 beginLaunch（新进程）
        let relaunched = LaunchSafety(directory: dir)
        let assessment = relaunched.beginLaunch()
        XCTAssertTrue(assessment.crashedLastLaunch)
        XCTAssertNil(assessment.suspectModuleID)
        relaunched.markLaunchStable()
    }

    func testCrashDuringModuleTrialNamesSuspect() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = safety.beginLaunch()
        safety.markLaunchStable()
        // 稳定后启用模块：试运行标记落盘，期间崩溃
        safety.beginModuleTrial(moduleID: "libvio")
        let relaunched = LaunchSafety(directory: dir)
        let assessment = relaunched.beginLaunch()
        XCTAssertTrue(assessment.crashedLastLaunch)
        XCTAssertEqual(assessment.suspectModuleID, "libvio")
        relaunched.markLaunchStable()
    }

    func testTrialEndClearsMarker() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = safety.beginLaunch()
        safety.beginModuleTrial(moduleID: "libvio")
        XCTAssertEqual(safety.currentTrialModuleID, "libvio")
        safety.endModuleTrial(moduleID: "libvio")
        XCTAssertNil(safety.currentTrialModuleID)
        // 试运行正常结束 + 首页稳定后，下次启动不误报
        safety.markLaunchStable()
        let relaunched = LaunchSafety(directory: dir)
        XCTAssertFalse(relaunched.beginLaunch().crashedLastLaunch)
        relaunched.markLaunchStable()
    }

    func testMarkStableKeepsTrialMarker() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = safety.beginLaunch()
        safety.beginModuleTrial(moduleID: "libvio")
        // 首页稳定定时器先于模块加载完成触发时，不能清掉试运行标记
        safety.markLaunchStable()
        XCTAssertEqual(safety.currentTrialModuleID, "libvio")
        safety.endModuleTrial(moduleID: "libvio")
    }

    func testFirstLaunchWithSafetyOnlyOnce() {
        let (safety, dir) = makeSafety()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 旧版本升级首启：无标记、无哨兵 → firstLaunchWithSafety
        let first = safety.beginLaunch()
        XCTAssertTrue(first.firstLaunchWithSafety)
        XCTAssertFalse(first.crashedLastLaunch)
        safety.markLaunchStable()
        // 之后正常启动不再报首次
        let second = LaunchSafety(directory: dir).beginLaunch()
        XCTAssertFalse(second.firstLaunchWithSafety)
        XCTAssertFalse(second.crashedLastLaunch)
    }

    // MARK: - 启用前隔离预检

    private func installModule(
        root: URL, id: String, mainJS: String
    ) throws -> SourceModule {
        let installer = ManifestInstaller(modulesRoot: root)
        let manifest = """
        {"id":"\(id)","name":"\(id)","version":"1.0","runtime":"js","api":1,
         "adult":false,"hosts":["example.com"],"capabilities":["search"]}
        """
        return try installer.installGuoApp(
            manifestData: Data(manifest.utf8), mainJS: Data(mainJS.utf8))
    }

    func testPreflightPassesHealthyModule() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let module = try installModule(root: root, id: "healthy", mainJS: """
            module.exports = {
              categories: function () { return [{id: "1", name: "电影"}]; },
              catalogPage: function (page, category) { return {items: [], hasMore: false}; }
            };
            """)
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: root,
            bridgeRoot: root.appendingPathComponent("bridges"))
        try await factory.preflight(module: module)
    }

    func testPreflightRejectsBrokenModule() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // main.js 顶层抛错：预检必须失败，调用方保持停用、不落盘启用
        let module = try installModule(root: root, id: "broken", mainJS: """
            throw new Error("boom");
            """)
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: root,
            bridgeRoot: root.appendingPathComponent("bridges"))
        do {
            try await factory.preflight(module: module)
            XCTFail("预检应拒绝顶层抛错的模块")
        } catch {
            // 期望路径
        }
    }

    func testPreflightRejectsMissingCategories() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let module = try installModule(root: root, id: "nocats", mainJS: """
            module.exports = {};
            """)
        let factory = ModuleEngineFactory(
            network: WhitelistNetworkClient(),
            modulesRoot: root,
            bridgeRoot: root.appendingPathComponent("bridges"))
        do {
            try await factory.preflight(module: module)
            XCTFail("预检应拒绝缺少 categories 的模块")
        } catch {
            // 期望路径
        }
    }
}
