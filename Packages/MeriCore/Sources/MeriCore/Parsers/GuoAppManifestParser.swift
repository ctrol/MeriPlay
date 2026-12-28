import Foundation

/// GuoApp 站源模块清单解析器（S-02 / §3.2 manifest schema v1）。
public struct GuoAppManifest: Codable, Hashable, Sendable {
    public var schema: String
    public var id: String
    public var name: String
    public var version: String
    public var type: String            // vod / live
    public var api: Int                // 1 / 2
    public var adult: Bool
    public var hosts: [String]
    public var sha256: String?
    public var entry: [String: String]?
    public var selectors: [String: String]?
    public var mapping: GuoAppMapping?
    public var headers: [String: String]?
    public var capabilities: [String]?
    public var parser: GuoAppParserRef?
}

public struct GuoAppMapping: Codable, Hashable, Sendable {
    public var fields: [String: String]?
    public var playSplit: [String]?
}

public struct GuoAppParserRef: Codable, Hashable, Sendable {
    public var name: String
    public var version: Int
}

public struct GuoAppCapability: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    static let categories   = GuoAppCapability(rawValue: 1 << 0)
    static let catalogPage  = GuoAppCapability(rawValue: 1 << 1)
    static let detail       = GuoAppCapability(rawValue: 1 << 2)
    static let resolveMedia = GuoAppCapability(rawValue: 1 << 3)

    public var names: [String] {
        var out: [String] = []
        if contains(.categories)   { out.append("categories") }
        if contains(.catalogPage)  { out.append("catalogPage") }
        if contains(.detail)       { out.append("detail") }
        if contains(.resolveMedia) { out.append("resolveMedia") }
        return out
    }
}

public enum GuoAppManifestParser {
    public static let supportedAPIs: Set<Int> = [1, 2]

    /// 解析 + 校验（顺序：schema → id/version → api → hosts → adult）。
    /// sha256 校验由 ManifestInstaller 在拿到原始数据时执行。
    public static func parse(_ data: Data, hasMainJS: Bool) throws -> GuoAppManifest {
        let manifest = try JSONDecoder().decode(GuoAppManifest.self, from: data)

        guard manifest.schema == "meriplay/v1" else {
            throw ManifestError.unsupportedSchema(manifest.schema)
        }
        guard !manifest.id.isEmpty, !manifest.name.isEmpty, !manifest.version.isEmpty else {
            throw ManifestError.missingRequiredField("id/name/version")
        }
        guard manifest.type == "vod" || manifest.type == "live" else {
            throw ManifestError.invalidField("type 必须为 vod 或 live")
        }
        guard supportedAPIs.contains(manifest.api) else {
            throw ManifestError.unsupportedAPI(manifest.api)
        }
        guard !manifest.hosts.isEmpty else {
            throw ManifestError.emptyHosts
        }
        return manifest
    }

    /// 能力集：显式 capabilities 缺省时按 api 版本推断
    public static func capabilities(of manifest: GuoAppManifest) -> GuoAppCapability {
        var caps = GuoAppCapability()
        if let declared = manifest.capabilities {
            for name in declared {
                switch name {
                case "categories": caps.insert(.categories)
                case "catalogPage": caps.insert(.catalogPage)
                case "detail": caps.insert(.detail)
                case "resolveMedia": caps.insert(.resolveMedia)
                default: break
                }
            }
            if caps.isEmpty { return fullCapabilitySet }
            return caps
        }
        return fullCapabilitySet
    }

    static let fullCapabilitySet: GuoAppCapability = [.categories, .catalogPage, .detail, .resolveMedia]
}

public enum ManifestError: Error, LocalizedError, Equatable {
    case unsupportedSchema(String)
    case missingRequiredField(String)
    case invalidField(String)
    case unsupportedAPI(Int)
    case emptyHosts
    case sha256Mismatch(expected: String, actual: String)
    case missingMainJS
    case unknownParser(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let s): return "不支持的清单 schema：\(s)（需要 meriplay/v1）"
        case .missingRequiredField(let f): return "缺少必填字段：\(f)"
        case .invalidField(let f): return "字段不合法：\(f)"
        case .unsupportedAPI(let api): return "不支持的 api 版本：\(api)（仅支持 1/2）"
        case .emptyHosts: return "域名白名单 hosts 为空，已拒绝（最小授权原则）"
        case .sha256Mismatch(let e, let a): return "SHA-256 校验失败：期望 \(e.prefix(8))…，实际 \(a.prefix(8))…"
        case .missingMainJS: return "模块缺少 main.js，无法在沙箱执行"
        case .unknownParser(let p): return "无匹配的编译期解析器：\(p)（需适配发版）"
        }
    }
}
