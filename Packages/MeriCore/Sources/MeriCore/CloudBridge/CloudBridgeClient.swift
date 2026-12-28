import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 云桥配置（S-08，可选、用户自建）：用户在自己部署的服务端运行 JAR 爬虫，
/// App 仅作为 HTTP 客户端消费 CatVod `Result` JSON；MeriPlay 不托管不分发任何云桥。
public struct CloudBridgeConfig: Codable, Equatable, Sendable {
    public var serverURL: String
    public var token: String

    public init(serverURL: String, token: String = "") {
        self.serverURL = serverURL
        self.token = token
    }

    var normalizedBase: String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")
            ? String(serverURL.trimmingCharacters(in: .whitespacesAndNewlines).dropLast())
            : serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum CloudBridgeError: Error, LocalizedError, Equatable {
    case notConfigured
    case invalidServerURL
    case insecureServerURL(String)
    case httpError(Int)
    case badResponse(String)
    case serverCode(Int, String?)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "云桥未配置：请先在「我的 → 云桥」填写自部署服务地址"
        case .invalidServerURL: return "云桥服务地址非法"
        case .insecureServerURL(let host): return "云桥地址必须为 HTTPS 或局域网地址：\(host)"
        case .httpError(let code): return "云桥服务返回 HTTP \(code)"
        case .badResponse(let why): return "云桥响应不符合契约：\(why)"
        case .serverCode(let code, let msg): return "云桥返回错误 code=\(code)\(msg.map { "：\($0)" } ?? "")"
        }
    }
}

/// 云桥客户端引擎（M2-5）：把 `needCloudBridge` 站点（csp_* JAR）的统一能力
/// 转发到用户自部署服务端，按 FongMi/CatVod `Result` 契约消费 JSON。
///
/// 端点契约（MeriPlay 云桥协议 v1）：
/// - `GET  {base}/v1/ping` → `{"code":1}` 健康检查
/// - `POST {base}/v1/site/{key}/home`     body `{ext}` → `{class, filters}`
/// - `POST {base}/v1/site/{key}/category` body `{tid,pg,ext}` → `{list, pagecount}`
/// - `POST {base}/v1/site/{key}/detail`   body `{id}` → `{list:[vod]}`
/// - `POST {base}/v1/site/{key}/search`   body `{wd,pg,ext}` → `{list}`
/// - `POST {base}/v1/site/{key}/player`   body `{flag,id}` → `{code,msg,parse,playUrl,url,header}`
/// 鉴权：`Authorization: Bearer <token>`（token 可空）。
/// 安全：仅允许 HTTPS；局域网调试允许 http 的环回 / 私网地址。
public final class CloudBridgeEngine: JSModuleEngine, VodSearchEngine, @unchecked Sendable {
    public let site: FongMiSite
    public let moduleID: String
    public let siteKey: String
    public let config: CloudBridgeConfig
    public let network: WhitelistNetworkClient

    public init(site: FongMiSite, moduleID: String, config: CloudBridgeConfig, network: WhitelistNetworkClient) {
        self.site = site
        self.moduleID = moduleID
        self.siteKey = site.key
        self.config = config
        self.network = network
    }

    // MARK: - 传输

    func validateServerURL() throws -> URL {
        let base = config.normalizedBase
        guard let url = URL(string: "\(base)/v1/ping"), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw CloudBridgeError.invalidServerURL
        }
        if scheme == "http", !Self.isPrivateHost(url.host ?? "") {
            throw CloudBridgeError.insecureServerURL(url.host ?? "?")
        }
        return url
    }

    /// 局域网白名单：环回 / 10.x / 172.16-31.x / 192.168.x / *.local
    static func isPrivateHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "::1" || lower.hasSuffix(".local") { return true }
        // 仅 IPv4 字面量按网段判定，避免 "10.evil.org" 这类域名被前缀误判
        let octets = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              octets.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let a = Int(octets[0]), let b = Int(octets[1]),
              octets.allSatisfy({ (Int($0) ?? 256) <= 255 }) else { return false }
        if a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        return false
    }

    func request(path: String, body: [String: Any]?) async throws -> [String: Any] {
        let base = config.normalizedBase
        guard let url = URL(string: base + path) else { throw CloudBridgeError.invalidServerURL }
        var httpRequest = URLRequest(url: url)
        httpRequest.httpMethod = "POST"
        httpRequest.timeoutInterval = network.policy.timeout
        if !config.token.isEmpty {
            httpRequest.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            httpRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await network.session.data(for: httpRequest)
        guard let http = response as? HTTPURLResponse else { throw CloudBridgeError.badResponse("非 HTTP 响应") }
        guard (200..<300).contains(http.statusCode) else { throw CloudBridgeError.httpError(http.statusCode) }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CloudBridgeError.badResponse("响应不是 JSON 对象")
        }
        // code != 1 且不是列表型结果 → 显式错误（CatVod Result 契约）
        if let code = FongMiMapper.number(obj["code"]), code != 1, obj["list"] == nil && obj["class"] == nil {
            throw CloudBridgeError.serverCode(code, FongMiMapper.string(obj["msg"]))
        }
        return obj
    }

    // MARK: - 健康检查

    /// 设置页「测试连接」：GET /v1/ping
    public func ping() async throws {
        guard let url = try? validateServerURL() else { throw CloudBridgeError.invalidServerURL }
        var httpRequest = URLRequest(url: url)
        httpRequest.timeoutInterval = network.policy.timeout
        if !config.token.isEmpty {
            httpRequest.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await network.session.data(for: httpRequest)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CloudBridgeError.badResponse("ping 失败")
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              FongMiMapper.number(obj["code"]) == 1 else {
            throw CloudBridgeError.badResponse("ping 响应应为 {\"code\":1}")
        }
    }

    // MARK: - JSModuleEngine

    public func categories() async throws -> [MediaCategory] {
        let obj = try await request(path: "/v1/site/\(siteKey)/home", body: ["ext": site.ext ?? ""])
        let classes = obj["class"] as? [[String: Any]] ?? []
        let filters = obj["filters"] as? [String: Any] ?? [:]
        return classes.compactMap { entry in
            guard let tid = FongMiMapper.string(entry["type_id"]) ?? FongMiMapper.number(entry["type_id"]).map(String.init),
                  let name = FongMiMapper.string(entry["type_name"]) else { return nil }
            var filterMap: [String: [String]] = [:]
            if let filterList = filters[tid] as? [[String: Any]] {
                for filter in filterList {
                    guard let key = FongMiMapper.string(filter["key"]) else { continue }
                    filterMap[key] = (filter["value"] as? [[String: Any]] ?? []).compactMap { FongMiMapper.string($0["n"]) }
                }
            }
            return MediaCategory(id: tid, name: name, filters: filterMap)
        }
    }

    public func catalogPage(category: String, page: Int) async throws -> (list: [MediaItem], hasMore: Bool) {
        let obj = try await request(
            path: "/v1/site/\(siteKey)/category",
            body: ["tid": category, "pg": page, "ext": site.ext ?? ""])
        let list = FongMiMapper.vodList(obj["list"], sourceId: moduleID, siteKey: siteKey)
        let pagecount = FongMiMapper.number(obj["pagecount"])
        return (list, pagecount.map { page < $0 } ?? !list.isEmpty)
    }

    public func detail(id: String) async throws -> MediaDetail {
        let vodID = FongMiMapper.stripSitePrefix(id, siteKey: siteKey)
        let obj = try await request(path: "/v1/site/\(siteKey)/detail", body: ["id": vodID])
        guard let list = obj["list"] as? [[String: Any]], let vod = list.first,
              let title = FongMiMapper.string(vod["vod_name"]) ?? FongMiMapper.string(vod["vod_id"]) else {
            throw CloudBridgeError.badResponse("detail 应返回 {list:[vod]}")
        }
        let rawID = FongMiMapper.string(vod["vod_id"]) ?? vodID
        let item = MediaItem(
            sourceId: moduleID,
            originId: FongMiMapper.makeOriginID(siteKey: siteKey, originID: rawID),
            title: title,
            cover: FongMiMapper.string(vod["vod_pic"]).flatMap(URL.init(string:)),
            remark: FongMiMapper.string(vod["vod_remarks"])
        )
        let lines = FongMiMapper.playLines(
            from: FongMiMapper.string(vod["vod_play_from"]) ?? "",
            urls: FongMiMapper.string(vod["vod_play_url"]) ?? "",
            sourceId: moduleID, siteKey: siteKey, originID: rawID)
        return MediaDetail(item: item, description: FongMiMapper.string(vod["vod_content"]), lines: lines)
    }

    public func resolveMedia(episodeID: String) async throws -> MediaSource {
        let parts = episodeID.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let flag = parts.count == 2 ? String(parts[0]) : ""
        let id = parts.count == 2 ? String(parts[1]) : episodeID
        let obj = try await request(
            path: "/v1/site/\(siteKey)/player",
            body: ["flag": flag, "id": id])
        if let code = FongMiMapper.number(obj["code"]), code != 1 {
            throw CloudBridgeError.serverCode(code, FongMiMapper.string(obj["msg"]))
        }
        var urlString = FongMiMapper.string(obj["url"]) ?? ""
        let playURL = FongMiMapper.string(obj["playUrl"]) ?? ""
        let parse = (FongMiMapper.number(obj["parse"]) ?? 0) == 1
        if urlString.isEmpty {
            guard !playURL.isEmpty else { throw CloudBridgeError.badResponse("player 未返回 url") }
            urlString = playURL + id
        } else if !playURL.isEmpty, !urlString.hasPrefix(playURL),
                      parse || !urlString.lowercased().hasPrefix("http") {
            urlString = playURL + urlString
        }
        guard let url = URL(string: urlString) else {
            throw CloudBridgeError.badResponse("player url 非法：\(urlString)")
        }
        return MediaSource(
            url: url,
            headers: FongMiMapper.headerMap(obj["header"]),
            format: .infer(urlString: urlString),
            needsParse: parse, parserName: parse ? "云桥解析" : nil,
            title: "\(siteKey) · 云桥播放"
        )
    }

    public func search(keyword: String, page: Int) async throws -> [MediaItem] {
        let obj = try await request(
            path: "/v1/site/\(siteKey)/search",
            body: ["wd": keyword, "pg": page, "ext": site.ext ?? ""])
        return FongMiMapper.vodList(obj["list"], sourceId: moduleID, siteKey: siteKey)
    }
}
