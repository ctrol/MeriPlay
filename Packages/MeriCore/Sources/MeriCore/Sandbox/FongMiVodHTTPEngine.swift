import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// FongMi type 0/1/4 静态 Vod-HTTP 站点引擎（S-03）。
///
/// 即标准 CatVod HTTP 采集接口：`api?ac=list/class`（分类）、`ac=videolist&t=&pg=`（列表）、
/// `ac=videolist&ids=`（详情）、`wd=`（搜索）；返回 CatVod JSON（`class` / `list`）。
/// 纯 Swift + WhitelistNetworkClient，不进沙箱。
public final class FongMiVodHTTPEngine: JSModuleEngine, VodSearchEngine, @unchecked Sendable {
    public let site: FongMiSite
    public let moduleID: String
    public let siteKey: String
    public let network: WhitelistNetworkClient
    private let whitelist: HostsWhitelist

    public init(site: FongMiSite, moduleID: String, network: WhitelistNetworkClient) {
        self.site = site
        self.moduleID = moduleID
        self.siteKey = site.key
        self.network = network
        let hosts = [URL(string: site.api)?.host].compactMap { $0 }
        self.whitelist = HostsWhitelist(hosts: hosts)
    }

    private var apiBase: String {
        site.api.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// api 可能自带 query（如 `.../at/json/?ac=list`），追加参数时正确接续。
    func buildURL(_ params: [String: String]) throws -> URL {
        let base = apiBase.hasSuffix("/") ? String(apiBase.dropLast()) : apiBase
        guard var components = URLComponents(string: base) else {
            throw SandboxError.scriptFailure("站点 api 非法：\(apiBase)")
        }
        // api 自带参数（如 token）与本次参数合并后统一排序，保证 URL 确定性
        let existing = (components.percentEncodedQuery ?? "")
            .split(separator: "&").map(String.init).filter { !$0.isEmpty }
        let merged = (existing + params.map { "\($0.key)=\($0.value)" }).sorted()
        components.percentEncodedQuery = merged.joined(separator: "&")
        guard let url = components.url else {
            throw SandboxError.scriptFailure("站点 api 无法构造请求：\(apiBase)")
        }
        return url
    }

    func fetchJSON(_ params: [String: String]) async throws -> [String: Any] {
        let url = try buildURL(params)
        let (data, response) = try await network.fetch(url: url, whitelist: whitelist)
        guard (200..<300).contains(response.statusCode) else {
            throw SandboxError.scriptFailure("站点返回 HTTP \(response.statusCode)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SandboxError.scriptFailure("站点响应非 UTF-8")
        }
        return try JSONC.parseObject(text)
    }

    // MARK: - JSModuleEngine

    public func categories() async throws -> [MediaCategory] {
        let obj = try await fetchJSON(["ac": "list"])
        let classes = obj["class"] as? [[String: Any]] ?? []
        return classes.compactMap { entry in
            guard let tid = FongMiMapper.string(entry["type_id"]) ?? FongMiMapper.number(entry["type_id"]).map(String.init),
                  let name = FongMiMapper.string(entry["type_name"]) else { return nil }
            return MediaCategory(id: tid, name: name)
        }
    }

    public func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool) {
        var params = ["ac": "videolist", "pg": String(page)]
        if !category.isEmpty { params["t"] = category }
        let obj = try await fetchJSON(params)
        let list = FongMiMapper.vodList(obj["list"], sourceId: moduleID, siteKey: siteKey)
        let pagecount = FongMiMapper.number(obj["pagecount"])
        let hasMore = pagecount.map { page < $0 } ?? !list.isEmpty
        return (list, hasMore)
    }

    public func detail(id: String) async throws -> MediaDetail {
        let vodID = FongMiMapper.stripSitePrefix(id, siteKey: siteKey)
        let obj = try await fetchJSON(["ac": "videolist", "ids": vodID])
        guard let list = obj["list"] as? [[String: Any]], let vod = list.first,
              let title = FongMiMapper.string(vod["vod_name"])
                  ?? (FongMiMapper.string(vod["vod_id"]) ?? FongMiMapper.number(vod["vod_id"]).map(String.init)) else {
            throw SandboxError.invalidExport("详情接口未返回条目：\(vodID)")
        }
        let rawID = FongMiMapper.string(vod["vod_id"]) ?? vodID
        let item = MediaItem(
            sourceId: moduleID,
            originId: FongMiMapper.makeOriginID(siteKey: siteKey, originID: rawID),
            title: title,
            cover: FongMiMapper.string(vod["vod_pic"]).flatMap(URL.init(string:)),
            remark: FongMiMapper.string(vod["vod_remarks"]),
            year: FongMiMapper.string(vod["vod_year"]),
            area: FongMiMapper.string(vod["vod_area"])
        )
        let lines = FongMiMapper.playLines(
            from: FongMiMapper.string(vod["vod_play_from"]) ?? "",
            urls: FongMiMapper.string(vod["vod_play_url"]) ?? "",
            sourceId: moduleID, siteKey: siteKey, originID: rawID)
        return MediaDetail(
            item: item,
            description: FongMiMapper.string(vod["vod_content"]),
            actors: FongMiMapper.string(vod["vod_actor"])?.split(separator: ",").map(String.init),
            directors: FongMiMapper.string(vod["vod_director"])?.split(separator: ",").map(String.init),
            lines: lines
        )
    }

    /// 静态源选集 `$` 后即播放地址（无需 playerContent 二次解析）。
    public func resolveMedia(episodeID: String) async throws -> MediaSource {
        let parts = episodeID.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let raw = parts.count == 2 ? String(parts[1]) : episodeID
        guard let url = URL(string: raw) else {
            throw SandboxError.invalidExport("播放地址非法：\(raw)")
        }
        if raw.lowercased().hasPrefix("magnet:") {
            throw SandboxError.scriptFailure("静态源返回磁力链接，请走 BT 引擎播放")
        }
        return MediaSource(
            url: url,
            format: .infer(urlString: raw),
            title: "\(siteKey) · 直连播放"
        )
    }

    public func search(keyword: String, page: Int) async throws -> [MediaItem] {
        let obj = try await fetchJSON(["ac": "videolist", "wd": keyword, "pg": String(page)])
        return FongMiMapper.vodList(obj["list"], sourceId: moduleID, siteKey: siteKey)
    }
}
