import Foundation

/// FongMi VodConfig 兼容解析器（S-01 / S-03）。
///
/// 实测 `xhztv.top/xhz`：顶层 `spider / wallpaper / sites / parses / lives / doh / rules / flags / ijk / ads`；
/// `spider: "http://…/Yoursmile.jar;md5;69DADB…"` 按 `;` 分段识别 md5 校验段。
public struct FongMiConfig: Sendable {
    public var spider: String?
    public var spiderMD5: String?
    public var wallpaper: URL?
    public var sites: [FongMiSite]
    public var parses: [FongMiParse]
    public var liveGroups: [LiveGroup]
    public var notice: String?
}

public struct FongMiParse: Codable, Hashable, Sendable {
    public var name: String
    public var type: Int          // 0=SNIFF, 1=JSON, 2=扩展
    public var url: String
    public var ext: [String: String]?
}

public enum FongMiConfigParser {
    /// 解析 VodConfig 文本（自动剔除 `//` 注释）。
    public static func parse(_ text: String) throws -> FongMiConfig {
        let obj = try JSONC.parseObject(text)
        return build(from: obj)
    }

    public static func build(from obj: [String: Any]) -> FongMiConfig {
        var config = FongMiConfig(sites: [], parses: [], liveGroups: [])

        if let spider = obj["spider"] as? String {
            // "url;md5;<md5>" 三段式
            let parts = spider.split(separator: ";").map(String.init)
            if parts.count >= 3, parts[1].lowercased() == "md5" {
                config.spider = parts[0]
                config.spiderMD5 = parts[2].uppercased()
            } else {
                config.spider = spider
            }
        }
        config.wallpaper = (obj["wallpaper"] as? String).flatMap(URL.init(string:))
        config.notice = obj["notice"] as? String

        // sites
        if let sites = obj["sites"] as? [[String: Any]] {
            config.sites = sites.compactMap { siteObject($0) }
        }

        // parses
        if let parses = obj["parses"] as? [[String: Any]] {
            config.parses = parses.compactMap { p in
                guard let name = p["name"] as? String,
                      let url = p["url"] as? String else { return nil }
                let type = (p["type"] as? NSNumber)?.intValue ?? 0
                let ext = p["ext"] as? [String: String]
                return FongMiParse(name: name, type: type, url: url, ext: ext)
            }
        }

        // lives（v1 简化：lives[].group → TXT 行解析）
        if let lives = obj["lives"] as? [[String: Any]] {
            var groups: [LiveGroup] = []
            for life in lives {
                guard let name = life["name"] as? String else { continue }
                if let group = life["group"] as? String {
                    groups.append(contentsOf: LiveTextParser.parseTXT(group))
                } else if let url = (life["url"] as? [[String: Any]])?.compactMap({ $0["url"] as? String }).first,
                          let remote = URL(string: url) {
                    // v1 保留 URL，由调用方异步拉取后回填
                    groups.append(LiveGroup(id: "live:\(name)", name: name, channels: [Channel(id: "pending:\(name)", name: url, urls: [ChannelLine(line: "URL", url: remote)])]))
                }
            }
            config.liveGroups = groups
        }

        return config
    }

    /// 单站点引擎分流（S-03）：
    /// type 0/1/4 → Vod-HTTP；type 3 + .js/js_ 前缀 → JS-Spider；type 3 + csp_* → 需云桥。
    public static func classify(type: Int, api: String) -> SiteEngine {
        switch type {
        case 0, 1, 4:
            return .vodHTTP
        case 3:
            let lower = api.lowercased()
            if lower.hasSuffix(".js") || lower.contains(".js?") || lower.hasPrefix("js_") {
                return .jsSpider
            }
            if lower.hasPrefix("csp_") || lower.hasSuffix(".jar") {
                return .needCloudBridge
            }
            return .incompatible
        default:
            return .incompatible
        }
    }

    static func siteObject(_ site: [String: Any]) -> FongMiSite? {
        guard let name = site["name"] as? String, !name.isEmpty else { return nil }
        let key = (site["key"] as? String) ?? name
        let type = (site["type"] as? NSNumber)?.intValue ?? 0
        let api = (site["api"] as? String) ?? ""
        let engine = classify(type: type, api: api)
        // 不可用站点默认关闭（S-04）
        let enabled = engine == .vodHTTP || engine == .jsSpider
        return FongMiSite(
            key: key, name: name, type: type, api: api,
            ext: site["ext"] as? String,
            searchable: (site["searchable"] as? NSNumber)?.intValue,
            filterable: (site["filterable"] as? NSNumber)?.intValue,
            engine: engine, enabled: enabled
        )
    }
}
