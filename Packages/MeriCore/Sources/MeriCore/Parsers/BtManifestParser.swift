import Foundation

/// BT 磁力模块清单（标准写法见 docs/module-format.md）。
///
/// 标准包与 GuoApp 模块一致：zip 内含 `manifest.json`（也接受旧名
/// `bt-manifest.json`），字段与 GuoApp 对齐：
/// `{id, name, version, description, type:"bt", runtime:"declarative",
///   api:1, adult, hosts, capabilities:["search"], search:{url,page,selectors}}`
/// BT 模块是声明式规则，不执行脚本：zip 内不允许带 main.js。
/// 存量 bt-manifest.json（schema:"meriplay/v1"）继续兼容导入。
public struct BTManifest: Codable, Hashable, Sendable {
    public var schema: String?
    public var id: String
    public var name: String
    public var version: String
    public var description: String?
    public var type: String?
    public var runtime: String?
    public var api: Int
    public var adult: Bool
    public var hosts: [String]
    public var sha256: String?
    public var capabilities: [String]?
    public var baseUrl: String?
    public var search: BTSearchRule
    public var parser: GuoAppParserRef?

    private enum CodingKeys: String, CodingKey {
        case schema, id, name, version, description, type, runtime, api, adult
        case hosts, sha256, capabilities, baseUrl, search, parser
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
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities)
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        search = try c.decodeIfPresent(BTSearchRule.self, forKey: .search) ?? BTSearchRule(url: "")
        parser = try c.decodeIfPresent(GuoAppParserRef.self, forKey: .parser)
        if hosts.isEmpty, let host = URL(string: search.url)?.host {
            hosts = [host]
        }
    }
}

public enum BtManifestParser {
    public static let supportedAPIs: Set<Int> = [1]

    /// 解析 + 校验（约束见 docs/module-format.md）。错误一律人话。
    public static func parse(_ data: Data) throws -> BTManifest {
        let manifest: BTManifest
        do {
            manifest = try JSONDecoder().decode(BTManifest.self, from: data)
        } catch {
            throw ManifestError.invalidManifest(GuoAppManifestParser.humanize(error))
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
        if let type = manifest.type, type != "bt" {
            throw ManifestError.invalidField("type 必须为 bt（当前为「\(type)」；GuoApp 模块请走 GuoApp 导入）")
        }
        if let runtime = manifest.runtime, runtime != "declarative" {
            throw ManifestError.invalidField("BT 模块 runtime 只能是 declarative（声明式规则，不执行脚本），当前为「\(runtime)」")
        }
        guard supportedAPIs.contains(manifest.api) else {
            throw ManifestError.unsupportedAPI(manifest.api)
        }
        guard !manifest.hosts.isEmpty else {
            throw ManifestError.emptyHosts
        }
        guard !manifest.search.url.isEmpty else {
            throw ManifestError.missingRequiredField("search.url（搜索地址模板）")
        }
        guard manifest.search.url.hasPrefix("https://") || manifest.search.url.hasPrefix("http://") else {
            throw ManifestError.invalidField("search.url 必须是 http(s) 地址")
        }
        guard manifest.search.url.contains("{keyword}") else {
            throw ManifestError.invalidField("search.url 必须包含 {keyword} 占位符")
        }
        if let page = manifest.search.page, !page.isEmpty, !page.contains("{page}") {
            throw ManifestError.invalidField("search.page 必须包含 {page} 占位符")
        }
        guard let row = manifest.search.selectors["row"], !row.isEmpty else {
            throw ManifestError.missingRequiredField("search.selectors.row（结果行选择器）")
        }
        if let searchHost = URL(string: manifest.search.url)?.host,
           !HostsWhitelist(hosts: manifest.hosts).allows(host: searchHost) {
            throw ManifestError.invalidField("search.url 的域名 \(searchHost) 不在 hosts 白名单内")
        }
        return manifest
    }

    public static func matchedParser(_ manifest: BTManifest) -> Bool {
        guard let parser = manifest.parser else { return true }
        return parser.name == "BtRuleParser" && parser.version == 1
    }
}
