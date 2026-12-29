import XCTest
@testable import MeriCore

final class InstallerTests: XCTestCase {

    var root: URL!
    var installer: ManifestInstaller!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meritests-\(UUID().uuidString)", isDirectory: true)
        installer = ManifestInstaller(modulesRoot: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    let guoAppManifest = """
    {
      "schema": "meriplay/v1",
      "id": "com.guoapp.module.example.theater",
      "name": "示例剧场模块",
      "version": "1.2.0",
      "type": "vod",
      "api": 2,
      "adult": false,
      "hosts": ["api.example.org", "cdn.example.org"],
      "capabilities": ["categories", "catalogPage", "detail", "resolveMedia"]
    }
    """

    func testGuoAppInstallWithMainJS() throws {
        let module = try installer.installGuoApp(
            manifestData: guoAppManifest.data(using: .utf8)!,
            mainJS: Data("export { categories };".utf8)
        )
        XCTAssertEqual(module.origin, .guoapp)
        XCTAssertEqual(module.engine, .quickjsSandbox)
        XCTAssertEqual(module.compatibilityBadge, "JS-Module · QuickJS 沙箱")
        XCTAssertFalse(module.enabled)   // 默认停用，由用户启用
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(module.id).appendingPathComponent("main.js").path))
    }

    func testGuoAppInstallWithoutMainJSHasParser() throws {
        var manifest = guoAppManifest
        manifest = manifest.replacingOccurrences(
            of: "\"capabilities\"",
            with: "\"parser\": {\"name\": \"VodHttpParser\", \"version\": 1},\n  \"capabilities\"")
        let module = try installer.installGuoApp(manifestData: manifest.data(using: .utf8)!, mainJS: nil)
        XCTAssertEqual(module.engine, .nativeDeclared)
    }

    func testGuoAppInstallWithoutMainJSUnknownParserRejected() {
        XCTAssertThrowsError(try installer.installGuoApp(
            manifestData: guoAppManifest.data(using: .utf8)!, mainJS: nil)) { error in
            XCTAssertEqual(error as? ManifestError, .unknownParser("（未声明）"))
        }
    }

    func testEmptyHostsRejected() throws {
        let text = guoAppManifest.replacingOccurrences(of: #"["api.example.org", "cdn.example.org"]"#, with: "[]")
        XCTAssertThrowsError(try GuoAppManifestParser.parse(text.data(using: .utf8)!, hasMainJS: true)) { error in
            XCTAssertEqual(error as? ManifestError, .emptyHosts)
        }
    }

    func testSHA256KnownVector() {
        // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        XCTAssertEqual(SHA256.hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // SHA-256("") = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        XCTAssertEqual(SHA256.hex(Data()),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // 长输入跨块校验
        let long = Data(repeating: 0x61, count: 1_000_000)
        XCTAssertEqual(SHA256.hex(long),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testSHA256MismatchThrows() throws {
        // manifest.sha256 语义：main.js 的 SHA-256。声明错误哈希 → 拒绝。
        var manifest = guoAppManifest
        manifest = manifest.replacingOccurrences(of: "\"adult\"", with: "\"sha256\": \"\(String(repeating: "0", count: 64))\",\n  \"adult\"")
        XCTAssertThrowsError(try installer.installGuoApp(manifestData: manifest.data(using: .utf8)!, mainJS: Data("x".utf8))) { error in
            guard case let ManifestError.sha256Mismatch(expected, _) = error else {
                return XCTFail("应为 sha256Mismatch")
            }
            XCTAssertEqual(expected, String(repeating: "0", count: 64))
        }
    }

    func testSHA256OfMainJSMatches() throws {
        let mainJS = Data("console.log('demo')".utf8)
        var manifest = guoAppManifest
        manifest = manifest.replacingOccurrences(
            of: "\"adult\"",
            with: "\"sha256\": \"\(SHA256.hex(mainJS))\",\n  \"adult\"")
        let module = try installer.installGuoApp(
            manifestData: manifest.data(using: .utf8)!, mainJS: mainJS)
        XCTAssertEqual(module.engine, .quickjsSandbox)
        // manifest 自身指纹被记录用于更新比对（S-09）
        XCTAssertNotNil(module.manifestSHA256)
        XCTAssertEqual(module.manifestSHA256?.count, 64)
    }

    func testBTManifestInstall() throws {
        let bt = """
        {
          "schema": "meriplay/v1",
          "id": "com.user.bt.private.library",
          "name": "私有资源库模块",
          "version": "1.0.0",
          "type": "bt",
          "adult": false,
          "hosts": ["user-owned.example.net"],
          "search": {"url": "https://user-owned.example.net/search?q={keyword}", "page": "&page={page}", "selectors": {"row": ".result", "title": ".title", "magnet": "a@href"}},
          "parser": {"name": "BtRuleParser", "version": 1}
        }
        """
        let module = try installer.installBT(manifestData: bt.data(using: .utf8)!)
        XCTAssertEqual(module.origin, .bt)
        XCTAssertEqual(module.compatibilityBadge, "BT-Module · BtRuleParser v1")
        XCTAssertNotNil(module.btSearch)
    }

    func testBTManifestRejectsGuoAppType() throws {
        let wrong = """
        {"schema": "meriplay/v1", "id": "x", "name": "x", "version": "1", "type": "vod",
         "hosts": ["a.example.org"], "search": {"url": "https://a.example.org/s"}}
        """
        XCTAssertThrowsError(try BtManifestParser.parse(wrong.data(using: .utf8)!))
    }

    func testUninstallLocalForbidden() {
        XCTAssertThrowsError(try installer.uninstall(moduleID: "local"))
    }
}
