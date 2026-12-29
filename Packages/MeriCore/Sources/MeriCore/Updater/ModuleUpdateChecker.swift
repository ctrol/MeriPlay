import Foundation

// MARK: - 模块在线目录与签名更新（S-09，M5-1）

/// 目录条目：指向用户自建/授权托管的模块清单，支持 SHA-256 指纹校验。
public struct CatalogEntry: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var url: URL
    /// manifest 文件 SHA-256（可选；提供则强制校验）
    public var sha256: String?
    /// GuoApp 模块 main.js 下载地址
    public var mainJS: URL?
    /// main.js SHA-256（与 manifest.sha256 语义一致，提供则强制校验）
    public var mainJSSHA256: String?
    /// guoapp / bt；缺省按 URL 文件名推断
    public var kind: String?
    public var hosts: [String]?

    public init(id: String, name: String, version: String, url: URL,
                sha256: String? = nil, mainJS: URL? = nil, mainJSSHA256: String? = nil,
                kind: String? = nil, hosts: [String]? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.url = url
        self.sha256 = sha256
        self.mainJS = mainJS
        self.mainJSSHA256 = mainJSSHA256
        self.kind = kind
        self.hosts = hosts
    }
}

public struct ModuleCatalog: Codable, Sendable {
    public var modules: [CatalogEntry]
    public init(modules: [CatalogEntry]) { self.modules = modules }
}

public struct UpdateCandidate: Identifiable, Sendable {
    public var id: String { entry.id }
    public var entry: CatalogEntry
    public var installedVersion: String?
    /// 版本号更高，或同版本但指纹已变化
    public var isUpdate: Bool

    public init(entry: CatalogEntry, installedVersion: String?, isUpdate: Bool) {
        self.entry = entry
        self.installedVersion = installedVersion
        self.isUpdate = isUpdate
    }
}

public enum CatalogError: LocalizedError, Equatable {
    case noCatalogURL
    case insecureURL(String)
    case badStatus(Int)
    case tooLarge
    case sha256Mismatch(expected: String, actual: String)
    case unknownKind(String)
    case invalidManifest

    public var errorDescription: String? {
        switch self {
        case .noCatalogURL: return "尚未配置模块目录地址"
        case .insecureURL(let s): return "仅允许 HTTPS 或局域网私网地址：\(s)"
        case .badStatus(let code): return "目录/模块请求返回 HTTP \(code)"
        case .tooLarge: return "响应超过 2MB 上限，已拒绝"
        case .sha256Mismatch(let expected, let actual):
            return "SHA-256 校验失败：期望 \(expected.prefix(12))，实际 \(actual.prefix(12))"
        case .unknownKind(let k): return "不支持的模块类型：\(k)"
        case .invalidManifest: return "目录 JSON 格式不合法"
        }
    }
}

/// 在线目录拉取、版本比较与指纹校验安装器（不内置任何公共目录地址）。
public final class ModuleUpdateChecker: @unchecked Sendable {
    private let network: WhitelistNetworkClient
    private let installer: ManifestInstaller
    private static let maxResponseBytes = 2 * 1024 * 1024

    public init(network: WhitelistNetworkClient, installer: ManifestInstaller) {
        self.network = network
        self.installer = installer
    }

    /// 目录与模块下载地址安全边界：HTTPS，或用户本机/局域网私网 HTTP 调试
    public static func isAllowedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        }
        return false
    }

    public func fetchCatalog(url: URL) async throws -> ModuleCatalog {
        guard Self.isAllowedURL(url) else { throw CatalogError.insecureURL(url.absoluteString) }
        let (data, response) = try await network.fetch(url: url)
        guard (200..<300).contains(response.statusCode) else {
            throw CatalogError.badStatus(response.statusCode)
        }
        guard data.count <= Self.maxResponseBytes else { throw CatalogError.tooLarge }
        guard let catalog = try? JSONDecoder().decode(ModuleCatalog.self, from: data) else {
            throw CatalogError.invalidManifest
        }
        return catalog
    }

    /// 对比已安装模块，产出可安装/可更新候选
    public func candidates(catalog: ModuleCatalog, installed: [SourceModule]) -> [UpdateCandidate] {
        catalog.modules.map { entry in
            let current = installed.first { $0.id == entry.id }
            let newer = Self.compareVersion(entry.version, current?.version ?? "") > 0
            let fingerprintChanged = current != nil && entry.sha256 != nil
                && entry.sha256?.lowercased() != current?.manifestSHA256?.lowercased()
            return UpdateCandidate(entry: entry,
                                   installedVersion: current?.version,
                                   isUpdate: newer || fingerprintChanged)
        }
    }

    /// 下载清单与可选 main.js，执行 SHA-256 校验后通过安装器落盘
    public func install(entry: CatalogEntry) async throws -> SourceModule {
        guard Self.isAllowedURL(entry.url) else { throw CatalogError.insecureURL(entry.url.absoluteString) }
        let allowedHosts = Set((entry.hosts ?? []) + [entry.url.host, entry.mainJS?.host].compactMap { $0 })
        let whitelist = HostsWhitelist(hosts: Array(allowedHosts))

        let (manifestData, manifestResponse) = try await network.fetch(url: entry.url, whitelist: whitelist)
        guard (200..<300).contains(manifestResponse.statusCode) else {
            throw CatalogError.badStatus(manifestResponse.statusCode)
        }
        guard manifestData.count <= Self.maxResponseBytes else { throw CatalogError.tooLarge }
        try verifySHA(manifestData, expected: entry.sha256)

        var mainJSData: Data?
        if let jsURL = entry.mainJS {
            guard Self.isAllowedURL(jsURL) else { throw CatalogError.insecureURL(jsURL.absoluteString) }
            let (data, response) = try await network.fetch(url: jsURL, whitelist: whitelist)
            guard (200..<300).contains(response.statusCode) else {
                throw CatalogError.badStatus(response.statusCode)
            }
            guard data.count <= Self.maxResponseBytes else { throw CatalogError.tooLarge }
            try verifySHA(data, expected: entry.mainJSSHA256)
            mainJSData = data
        }

        let kind = (entry.kind ?? (entry.url.lastPathComponent == "bt-manifest.json" ? "bt" : "guoapp")).lowercased()
        switch kind {
        case "bt":
            return try installer.installBT(manifestData: manifestData)
        case "guoapp":
            return try installer.installGuoApp(manifestData: manifestData, mainJS: mainJSData)
        default:
            throw CatalogError.unknownKind(kind)
        }
    }

    private func verifySHA(_ data: Data, expected: String?) throws {
        guard let expected, !expected.isEmpty else { return }
        let actual = SHA256.hex(data)
        guard actual.lowercased() == expected.lowercased() else {
            throw CatalogError.sha256Mismatch(expected: expected, actual: actual)
        }
    }

    /// 轻量语义版本比较：1.2.0 > 1.10.0 为 false，未知格式退化为字典序
    public static func compareVersion(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.split(separator: ".").map(String.init)
        let b = rhs.split(separator: ".").map(String.init)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let x = i < a.count ? a[i] : "0"
            let y = i < b.count ? b[i] : "0"
            if let xi = Int(x), let yi = Int(y) {
                if xi != yi { return xi > yi ? 1 : -1 }
            } else if x != y {
                return x > y ? 1 : -1
            }
        }
        return 0
    }
}
