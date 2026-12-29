import Foundation

/// 模块安装器（S-02 / T-05 / §3.2 校验顺序）：
/// schema → id/version → sha256 →（vod/live 才校验）api → hosts → adult → 引擎判定。
public final class ManifestInstaller: @unchecked Sendable {
    /// 模块安装根目录（App Documents/modules；测试注入临时目录）
    public let modulesRoot: URL
    /// 严格模式：main.js 缺失且无匹配解析器时拒绝安装
    public var strictParserMatch: Bool = true

    public init(modulesRoot: URL) {
        try? FileManager.default.createDirectory(at: modulesRoot, withIntermediateDirectories: true)
        self.modulesRoot = modulesRoot
    }

    // MARK: - GuoApp 模块

    /// 安装 GuoApp 模块。`mainJS` 为 zip 中解出的 main.js 内容（可为 nil → 纯配置降级）。
    /// 注意：manifest.sha256 语义为 **main.js 的 SHA-256**（哈希不可自证，不能校验 manifest 自身）；
    /// manifest 自身的 SHA-256 一律计算并记录（module.manifestSHA256），用于更新比对。
    public func installGuoApp(manifestData: Data, mainJS: Data?) throws -> SourceModule {
        let manifest = try GuoAppManifestParser.parse(manifestData, hasMainJS: mainJS != nil)
        let manifestSHA = SHA256.hex(manifestData)

        if let declared = manifest.sha256, !declared.isEmpty, let mainJS {
            let expected = declared.lowercased()
            let actual = SHA256.hex(mainJS)
            guard expected == actual else {
                throw ManifestError.sha256Mismatch(expected: expected, actual: actual)
            }
        }

        // 引擎判定
        let engine: ModuleEngine
        if mainJS != nil {
            engine = .quickjsSandbox
        } else {
            let parserName = manifest.parser?.name
            guard let parserName, Self.nativeParsers.contains(parserName) else {
                if strictParserMatch {
                    throw ManifestError.unknownParser(parserName ?? "（未声明）")
                }
                engine = .nativeDeclared
                return try persistGuoApp(manifest: manifest, mainJS: nil, manifestSHA: manifestSHA, engine: engine)
            }
            engine = .nativeDeclared
        }

        return try persistGuoApp(manifest: manifest, mainJS: mainJS, manifestSHA: manifestSHA, engine: engine)
    }

    static let nativeParsers: Set<String> = ["VodHttpParser", "BtRuleParser"]

    func persistGuoApp(manifest: GuoAppManifest, mainJS: Data?, manifestSHA: String, engine: ModuleEngine) throws -> SourceModule {
        let moduleDir = modulesRoot.appendingPathComponent(manifest.id, isDirectory: true)
        try FileManager.default.createDirectory(at: moduleDir, withIntermediateDirectories: true)
        try manifestDataFor(manifest).write(to: moduleDir.appendingPathComponent("manifest.json"))
        if let mainJS {
            try mainJS.write(to: moduleDir.appendingPathComponent("main.js"))
        }
        try metadata(manifest: manifest, sha: manifestSHA).write(to: moduleDir.appendingPathComponent("install-meta.json"))

        return SourceModule(
            id: manifest.id, name: manifest.name, version: manifest.version,
            origin: .guoapp, kind: manifest.kind,
            api: manifest.api, hosts: manifest.hosts, adult: manifest.adult,
            enabled: false, available: true,
            compatibilityBadge: engine == .quickjsSandbox ? "JS-Module · QuickJS 沙箱" : "声明式 \(manifest.parser?.name ?? "?")",
            engine: engine,
            parserName: manifest.parser?.name,
            manifestSHA256: manifestSHA
        )
    }

    func manifestDataFor(_ manifest: GuoAppManifest) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(manifest)) ?? Data()
    }

    struct InstallMeta: Codable {
        var installedAt: Date
        var sha256: String
    }

    func metadata(manifest: GuoAppManifest, sha: String) -> Data {
        let meta = InstallMeta(installedAt: Date(), sha256: sha)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(meta)) ?? Data()
    }

    // MARK: - BT 模块

    /// 安装 BT 模块。标准包为 zip（manifest.json 声明式规则）；mainJS 非空表示
    /// 包内带了脚本，BT 模块不执行脚本，直接拒绝并说明原因。
    public func installBT(manifestData: Data, mainJS: Data? = nil) throws -> SourceModule {
        if mainJS != nil {
            throw ManifestError.invalidField("BT 模块只支持声明式 search 规则，不执行 main.js；请移除脚本后重新打包")
        }
        let manifest = try BtManifestParser.parse(manifestData)
        // BT 清单无脚本，manifest.sha256 不参与自校验（哈希不可自证）；
        // 此处计算并记录清单指纹，供「声明式模块校验与更新」（S-09）版本比对。
        let manifestSHA = SHA256.hex(manifestData)
        guard BtManifestParser.matchedParser(manifest) else {
            throw ManifestError.unknownParser(manifest.parser?.name ?? "?")
        }

        let moduleDir = modulesRoot.appendingPathComponent(manifest.id, isDirectory: true)
        try FileManager.default.createDirectory(at: moduleDir, withIntermediateDirectories: true)
        try manifestData.write(to: moduleDir.appendingPathComponent("manifest.json"))
        try manifestData.write(to: moduleDir.appendingPathComponent("bt-manifest.json"))

        return SourceModule(
            id: manifest.id, name: manifest.name, version: manifest.version,
            origin: .bt, kind: .bt,
            hosts: manifest.hosts, adult: manifest.adult,
            enabled: false, available: true,
            compatibilityBadge: "BT-Module · BtRuleParser v1",
            engine: .nativeDeclared,
            manifestSHA256: manifestSHA,
            btSearch: manifest.search
        )
    }

    // MARK: - 卸载（保留用户数据：不触碰追剧/历史）

    @discardableResult
    public func uninstall(moduleID: String, allowLocal: Bool = false) throws -> Bool {
        guard allowLocal || moduleID != "local" else {
            throw ManifestError.invalidField("本地能力常驻不可卸载")
        }
        let moduleDir = modulesRoot.appendingPathComponent(moduleID, isDirectory: true)
        guard FileManager.default.fileExists(atPath: moduleDir.path) else { return false }
        try FileManager.default.removeItem(at: moduleDir)
        return true
    }
}
