import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MeriCore

/// M5-1 模块在线目录与签名更新 + M5-2 DLNA 安全边界。
final class ModuleCatalogTests: XCTestCase {
    override func setUp() { super.setUp(); StubURLProtocol.reset() }

    private let manifestJSON = """
    {
      "schema": "meriplay/v1",
      "id": "bt.demo",
      "name": "自有 BT 模块",
      "version": "1.2.0",
      "type": "bt",
      "adult": false,
      "hosts": ["user-owned.example.local"],
      "search": {"url": "https://user-owned.example.local/search?q={keyword}", "selectors": {"row": ".item"}},
      "parser": {"name": "BtRuleParser", "version": 1}
    }
    """

    private func makeChecker() -> ModuleUpdateChecker {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let network = WhitelistNetworkClient(
            policy: .init(strictWhitelist: false), session: URLSession(configuration: config))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meriplay-catalog-\(UUID().uuidString)", isDirectory: true)
        return ModuleUpdateChecker(network: network, installer: ManifestInstaller(modulesRoot: root))
    }

    func testAllowedURLsAndVersionCompare() {
        XCTAssertTrue(ModuleUpdateChecker.isAllowedURL(URL(string: "https://catalog.example.com/index.json")!))
        XCTAssertTrue(ModuleUpdateChecker.isAllowedURL(URL(string: "http://192.168.1.8/catalog.json")!))
        XCTAssertTrue(ModuleUpdateChecker.isAllowedURL(URL(string: "http://myserver.local/c.json")!))
        XCTAssertFalse(ModuleUpdateChecker.isAllowedURL(URL(string: "http://catalog.example.com/index.json")!))
        XCTAssertFalse(ModuleUpdateChecker.isAllowedURL(URL(string: "ftp://catalog.example.com/index.json")!))

        XCTAssertEqual(ModuleUpdateChecker.compareVersion("1.10.0", "1.2.0"), 1)
        XCTAssertEqual(ModuleUpdateChecker.compareVersion("1.2.0", "1.2.0"), 0)
        XCTAssertEqual(ModuleUpdateChecker.compareVersion("1.2", "1.2.1"), -1)
    }

    func testCatalogCandidatesAndVerifiedInstall() async throws {
        let checker = makeChecker()
        let manifestData = Data(manifestJSON.utf8)
        let sha = SHA256.hex(manifestData)
        let catalog = """
        {"modules":[{"id":"bt.demo","name":"自有 BT 模块","version":"1.2.0",
        "url":"https://modules.example.local/bt-manifest.json","sha256":"\(sha)","kind":"bt"}]}
        """
        StubURLProtocol.handler = { request in
            if request.url?.path == "/index.json" { return (200, Data(catalog.utf8)) }
            if request.url?.path == "/bt-manifest.json" { return (200, manifestData) }
            return (404, Data())
        }
        let parsed = try await checker.fetchCatalog(
            url: URL(string: "https://modules.example.local/index.json")!)
        XCTAssertEqual(parsed.modules.count, 1)

        let installed = SourceModule(id: "bt.demo", name: "旧版", version: "1.0.0",
                                     origin: .bt, kind: .bt, engine: .nativeDeclared)
        let candidates = checker.candidates(catalog: parsed, installed: [installed])
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].installedVersion, "1.0.0")
        XCTAssertTrue(candidates[0].isUpdate)

        let module = try await checker.install(entry: parsed.modules[0])
        XCTAssertEqual(module.id, "bt.demo")
        XCTAssertEqual(module.version, "1.2.0")
        XCTAssertEqual(module.origin, .bt)
    }

    func testSHA256MismatchRejected() async {
        let checker = makeChecker()
        let catalog = """
        {"modules":[{"id":"bt.demo","name":"X","version":"1.2.0",
        "url":"https://modules.example.local/bt-manifest.json",
        "sha256":"0000000000000000000000000000000000000000000000000000000000000000","kind":"bt"}]}
        """
        StubURLProtocol.handler = { request in
            if request.url?.path == "/index.json" { return (200, Data(catalog.utf8)) }
            return (200, Data(self.manifestJSON.utf8))
        }
        do {
            _ = try await checker.install(entry: catalogModules(try await checker.fetchCatalog(
                url: URL(string: "https://modules.example.local/index.json")!)))
            XCTFail("指纹不匹配应拒绝安装")
        } catch CatalogError.sha256Mismatch {
            XCTAssertTrue(true)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func catalogModules(_ catalog: ModuleCatalog) -> CatalogEntry { catalog.modules[0] }

    func testDLNAHelpersAndPrivateBoundary() async {
        XCTAssertTrue(DLNADiscoverer.isPrivateHost("192.168.0.10"))
        XCTAssertTrue(DLNADiscoverer.isPrivateHost("10.1.2.3"))
        XCTAssertTrue(DLNADiscoverer.isPrivateHost("172.31.255.1"))
        XCTAssertTrue(DLNADiscoverer.isPrivateHost("tv.local"))
        XCTAssertFalse(DLNADiscoverer.isPrivateHost("8.8.8.8"))
        XCTAssertFalse(DLNADiscoverer.isPrivateHost("172.32.0.1"))

        let xml = "<root><friendlyName>客厅电视</friendlyName><controlURL>/upnp/control/AVTransport</controlURL></root>"
        XCTAssertEqual(DLNADiscoverer.extractTag("friendlyName", from: xml), "客厅电视")
        XCTAssertEqual(DLNADiscoverer.extractTag("controlURL", from: xml), "/upnp/control/AVTransport")

        let device = DLNADevice(name: "TV", usn: "uuid:1",
                                location: URL(string: "http://192.168.1.2/desc.xml")!,
                                controlURL: URL(string: "http://8.8.8.8/control")!)
        do {
            try await DLNAController().play(device: device)
            XCTFail("公网控制地址应被拒绝")
        } catch DLNAError.privateNetworkOnly {
            XCTAssertTrue(true)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
