import Foundation

/// GuoApp 站源模块清单（真实 GuoApp 写法 + MeriPlay 存量格式兼容）。
///
/// 真实 GuoApp 模块的 manifest.json 形如：
/// `{id, name, version, description, runtime:"js", api:1, adult, hosts,
///   capabilities:["search"], browserFingerprint, baseUrl, noHostRotation}`
/// 没有 `schema`、没有 `type`、没有 `sha256`。早期 MeriPlay 自拟格式带
/// `schema:"meriplay/v1"` 与 `type:"vod"/"live"`，两者都必须能导入。
public struct GuoAppManifest: Codable, Hashable, Sendable {
    public var schema: String?
    public var id: String
    public var name: String
    public var version: String
    public var description: String?
    /// 存量格式字段：vod / live；真实 GuoApp 缺省为 vod
    public var type: String?
    /// 真实 GuoApp 字段："js" 表示 main.js 沙箱模块
    public var runtime: String?
    public var api: Int                // 1 / 2，缺省 1
    public var adult: Bool             // 缺省 false
    public var hosts: [String]
    public var sha256: String?
    public var entry: [String: String]?
    public var selectors: [String: String]?
    public var mapping: GuoAppMapping?
    public var headers: [String: String]?
    public var capabilities: [String]?
    public var parser: GuoAppParserRef?
    /// 真实 GuoApp 字段：模块主页/默认站点地址
    public var baseUrl: String?
    /// 真实 GuoApp 字段：是否需要浏览器指纹式请求头（仅记录，请求头由模块自带）
    public var browserFingerprint: Bool?
    /// 真实 GuoApp 字段：是否禁止宿主做域名轮换
    public var noHostRotation: Bool?

    /// 是否为真实 GuoApp 写法（无自拟 schema，或显式 runtime:"js"）
    public var isNativeGuoApp: Bool {
        runtime == "js" || schema == nil
    }

    public var kind: ModuleKind { type == "live" ? .live : .vod }

    private enum CodingKeys: String, CodingKey {
        case schema, id, name, version, description, type, runtime, api, adult
        case hosts, sha256, entry, selectors, mapping, headers, capabilities
        case parser, baseUrl, browserFingerprint, noHostRotation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        runtime = try c.decodeIfPresent(String.self, forKey: .runtime)
        api = try c.decodeIfPresent(Int.self, forKey: .api) ?? 1
        adult = try c.decodeIfPresent(Bool.self, forKey: .adult) ?? false
        hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? []
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        entry = try c.decodeIfPresent([String: String].self, forKey: .entry)
        selectors = try c.decodeIfPresent([String: String].self, forKey: .selectors)
        mapping = try c.decodeIfPresent(GuoAppMapping.self, forKey: .mapping)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities)
        parser = try c.decodeIfPresent(GuoAppParserRef.self, forKey: .parser)
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        browserFingerprint = try c.decodeIfPresent(Bool.self, forKey: .browserFingerprint)
        noHostRotation = try c.decodeIfPresent(Bool.self, forKey: .noHostRotation)
        // hosts 缺省时从 baseUrl 推导单个域名，避免真实模块被误拒
        if hosts.isEmpty, let baseUrl, let host = URL(string: baseUrl)?.host {
            hosts = [host]
        }
    }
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
    static let search       = GuoAppCapability(rawValue: 1 << 4)

    public var names: [String] {
        var out: [String] = []
        if contains(.categories)   { out.append("categories") }
        if contains(.catalogPage)  { out.append("catalogPage") }
        if contains(.detail)       { out.append("detail") }
        if contains(.resolveMedia) { out.append("resolveMedia") }
        if contains(.search)       { out.append("search") }
        return out
    }
}

public enum GuoAppManifestParser {
    public static let supportedAPIs: Set<Int> = [1, 2]

    /// 解析 + 校验。错误一律转成人话（ManifestError），不向用户抛 DecodingError 原文。
    /// sha256 校验由 ManifestInstaller 在拿到原始数据时执行。
    public static func parse(_ data: Data, hasMainJS: Bool) throws -> GuoAppManifest {
        let manifest: GuoAppManifest
        do {
            manifest = try JSONDecoder().decode(GuoAppManifest.self, from: data)
        } catch {
            throw ManifestError.invalidManifest(Self.humanize(error))
        }

        if let schema = manifest.schema, schema != "meriplay/v1" {
            throw ManifestError.unsupportedSchema(schema)
        }
        guard !manifest.id.isEmpty else {
            throw ManifestError.missingRequiredField("id（模块唯一标识）")
        }
        guard !manifest.name.isEmpty else {
            throw ManifestError.missingRequiredField("name（模块名称）")
        }
        guard !manifest.version.isEmpty else {
            throw ManifestError.missingRequiredField("version（模块版本）")
        }
        if let type = manifest.type, type != "vod", type != "live" {
            throw ManifestError.invalidField("type 只能是 vod 或 live，当前为「\(type)」")
        }
        if let runtime = manifest.runtime, runtime != "js" {
            throw ManifestError.invalidField("runtime 只能是 js，当前为「\(runtime)」")
        }
        guard supportedAPIs.contains(manifest.api) else {
            throw ManifestError.unsupportedAPI(manifest.api)
        }
        guard !manifest.hosts.isEmpty else {
            throw ManifestError.emptyHosts
        }
        return manifest
    }

    /// DecodingError → 人话
    static func humanize(_ error: Error) -> String {
        guard let decodeError = error as? DecodingError else {
            return "manifest.json 不是合法的 JSON，请检查括号与逗号"
        }
        switch decodeError {
        case .dataCorrupted:
            return "manifest.json 不是合法的 JSON，请检查括号与逗号"
        case .keyNotFound(let key, _):
            return "manifest.json 缺少字段「\(key.stringValue)」"
        case .typeMismatch(_, let context):
            let field = context.codingPath.last?.stringValue ?? "?"
            return "manifest.json 字段「\(field)」类型不对"
        case .valueNotFound(_, let context):
            let field = context.codingPath.last?.stringValue ?? "?"
            return "manifest.json 字段「\(field)」不能为空"
        @unknown default:
            return "manifest.json 解析失败"
        }
    }

    /// 能力集：真实 GuoApp 的 capabilities 常只声明增量能力（如 ["search"]），
    /// 基础四能力（categories/catalogPage/detail/resolveMedia）默认具备，
    /// 声明项在其上叠加；存量格式显式声明时以声明为准（但 search 始终叠加）。
    public static func capabilities(of manifest: GuoAppManifest) -> GuoAppCapability {
        guard let declared = manifest.capabilities, !declared.isEmpty else {
            return fullCapabilitySet
        }
        var caps = GuoAppCapability()
        for name in declared {
            switch name {
            case "categories": caps.insert(.categories)
            case "catalogPage": caps.insert(.catalogPage)
            case "detail": caps.insert(.detail)
            case "resolveMedia": caps.insert(.resolveMedia)
            case "search": caps.insert(.search)
            default: break
            }
        }
        if manifest.isNativeGuoApp {
            // 真实 GuoApp：capabilities 是增量声明，不代表缺少基础能力
            caps.formUnion(fullCapabilitySet)
        }
        return caps.isEmpty ? fullCapabilitySet : caps
    }

    static let fullCapabilitySet: GuoAppCapability = [.categories, .catalogPage, .detail, .resolveMedia]
}

public enum ManifestError: Error, LocalizedError, Equatable {
    case unsupportedSchema(String)
    case missingRequiredField(String)
    case invalidField(String)
    case invalidManifest(String)
    case unsupportedAPI(Int)
    case emptyHosts
    case sha256Mismatch(expected: String, actual: String)
    case missingMainJS
    case unknownParser(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let s): return "不支持的清单 schema：\(s)"
        case .missingRequiredField(let f): return "manifest 缺少必填字段：\(f)"
        case .invalidField(let f): return "manifest 字段不合法：\(f)"
        case .invalidManifest(let f): return f
        case .unsupportedAPI(let api): return "不支持的 api 版本：\(api)（仅支持 1/2）"
        case .emptyHosts: return "域名白名单 hosts 为空，已拒绝（最小授权原则）"
        case .sha256Mismatch(let e, let a): return "SHA-256 校验失败：期望 \(e.prefix(8))…，实际 \(a.prefix(8))…"
        case .missingMainJS: return "模块缺少 main.js，无法在沙箱执行"
        case .unknownParser(let p): return "无匹配的编译期解析器：\(p)（需适配发版）"
        }
    }
}
