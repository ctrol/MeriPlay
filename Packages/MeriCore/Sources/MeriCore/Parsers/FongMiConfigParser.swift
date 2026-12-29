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
    /// `lives[].url[]` 远端订阅地址（M4-2，交由 App 层经白名单异步拉取）
    public var liveSources: [LiveSourceRef]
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
        var config = FongMiConfig(sites: [], parses: [], liveGroups: [], liveSources: [])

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

        // lives（M4-2：内嵌 group → TXT 解析；url / url[] → 远端订阅引用 + EPG）
        if let lives = obj["lives"] as? [[String: Any]] {
            var groups: [LiveGroup] = []
            for life in lives {
                let name = (life["name"] as? String) ?? "直播源"
                if let group = life["group"] as? String {
                    let parsed = LiveTextParser.isM3U(group)
                        ? LiveTextParser.parseM3U(group)
                        : LiveTextParser.parseTXT(group)
                    for g in parsed {
                        // 单一分组沿用订阅名（与 FongMi 的 lives[].name 一致）；
                        // 多分组附加分组名以避免不同订阅的同名分组相互覆盖。
                        let label = parsed.count == 1 || g.name == "默认分组"
                            ? name : "\(name) · \(g.name)"
                        let channels = g.channels.map { ch -> Channel in
                            var copy = ch
                            copy.id = "live:\(name):\(ch.id)"
                            return copy
                        }
                        groups.append(LiveGroup(id: "live:\(name):\(label)", name: label, channels: channels))
                    }
                }
                let rawURLs: [String] = {
                    if let list = life["url"] as? [[String: Any]] {
                        return list.compactMap { $0["url"] as? String }
                    }
                    if let strings = life["url"] as? [String] { return strings }
                    if let single = life["url"] as? String { return [single] }
                    return []
                }()
                let urls = rawURLs.flatMap { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
                    .compactMap { URL(string: $0) }
                if !urls.isEmpty {
                    let epg = ((life["epg"] as? String) ?? (life["epgUrl"] as? String))
                        .flatMap(URL.init(string:))
                    config.liveSources.append(LiveSourceRef(name: name, urls: urls, epgURL: epg))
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
