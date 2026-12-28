import Foundation

/// BT 模块清单解析器（T-05，bt-manifest.json schema v1）。
/// 与 GuoApp 模块为独立来源类型：无 api / capabilities 字段，产出 MagnetResult。
public struct BTManifest: Codable, Hashable, Sendable {
    public var schema: String
    public var id: String
    public var name: String
    public var version: String
    public var type: String            // 必须为 "bt"
    public var adult: Bool
    public var hosts: [String]
    public var sha256: String?
    public var search: BTSearchRule
    public var parser: GuoAppParserRef?
}

public enum BtManifestParser {
    /// 解析 + 校验。type 必须为 "bt"，hosts 不允许为空。
    public static func parse(_ data: Data) throws -> BTManifest {
        let manifest = try JSONDecoder().decode(BTManifest.self, from: data)

        guard manifest.schema == "meriplay/v1" else {
            throw ManifestError.unsupportedSchema(manifest.schema)
        }
        guard !manifest.id.isEmpty, !manifest.name.isEmpty, !manifest.version.isEmpty else {
            throw ManifestError.missingRequiredField("id/name/version")
        }
        guard manifest.type == "bt" else {
            throw ManifestError.invalidField("type 必须为 \"bt\"（GuoApp 模块请走 GuoApp 导入）")
        }
        guard !manifest.hosts.isEmpty else {
            throw ManifestError.emptyHosts
        }
        guard !manifest.search.url.isEmpty else {
            throw ManifestError.missingRequiredField("search.url")
        }
        guard manifest.search.url.hasPrefix("https://") || manifest.search.url.hasPrefix("http://") else {
            throw ManifestError.invalidField("search.url 必须是 http(s) URL")
        }
        return manifest
    }

    /// BT 模块与编译期解析器的匹配（导入预检展示）
    public static func matchedParser(_ manifest: BTManifest) -> Bool {
        guard let parser = manifest.parser else { return true }
        return parser.name == "BtRuleParser" && parser.version == 1
    }
}
