import CQuickJS
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 引擎方言：GuoApp api 1/2（`__exports.categories/...`）与 FongMi JS 蜘蛛
/// （全局 `init/homeContent/...`）共用同一个 QuickJS 运行时，导出契约不同。
public enum EngineDialect: String, Sendable {
    case guoappAPI
    case fongmiSpider
}

/// FongMi JS 蜘蛛（type 3，api 指向 `.js` / `js:` 内联）的加载与契约映射。
///
/// 蜘蛛 js 先经 `FongMiSpiderLoader` 解析来源（`js:` 内联 / 远程 `.js` 下载缓存），
/// 再注入 QuickJS 上下文：`FongMiSpiderShim`（pdfh/pdfa/pd/req 兼容层）→ 蜘蛛代码
/// → 若定义 `init(cfg)` 则以 `{"type":"meriplay","ext":<ext>}` 调用。
///
/// 契约映射（FongMi/TV Spider 语义 → MeriPlay 统一模型）：
/// | 蜘蛛方法                     | 统一能力                       |
/// |------------------------------|--------------------------------|
/// | homeContent(filter)          | categories()                   |
/// | categoryContent(tid,pg,…)    | catalogPage(category:page:)    |
/// | detailContent(id)            | detail(id:)                    |
/// | searchContent(Page)(key,…)   | search(keyword:page:)          |
/// | playerContent(flag,id,…)     | resolveMedia(episodeID:)       |
/// 选集 `Episode.raw` 编码为 `<flag>@<id>`，resolveMedia 时拆分。
public extension QuickJSEngine {

    // MARK: - 蜘蛛加载

    /// 注入兼容层与蜘蛛代码，并切换方言。`ext` 原样透传给 init(cfg).ext。
    func loadSpider(spiderJS: String, ext: String?, baseURL: String?) throws {
        // 线程亲和：与 GuoApp loadModule 一致，全部 ctx 访问在 JS 线程
        try jsExecutor.sync { [self] in
        try withContext { ctx in
            installHostObject(in: ctx)
            try evalRaw(FongMiSpiderShim.source, in: ctx)
            try evalRaw(
                "globalThis.__spider = { ext: \(jsonLiteral(ext ?? "")), baseUrl: \(jsonLiteral(baseURL ?? "")) };",
                in: ctx)
            try evalRaw(spiderJS, in: ctx)
            try evalRaw(
                "if (typeof init === 'function') { try { globalThis.__initResult = init(globalThis.__spider); } catch (e) { throw new Error('init() 失败: ' + e); } }",
                in: ctx)
            self.dialect = .fongmiSpider
        }
        }
    }

    // MARK: - 全局函数调用（蜘蛛契约）

    /// 调用全局函数并 JSON 序列化；未定义或返回 undefined → nil。
    func callGlobalFunction(name: String, args: String) throws -> Any? {
        let script = "JSON.stringify(typeof \(name) === 'function' ? (\(name)(\(args)) ?? null) : null)"
        let json = try withContext { ctx -> String in
            let result = try evalKeep(script, in: ctx)
            defer { JS_FreeValue(ctx, result) }
            guard let cstr = JS_ToCString(ctx, result) else {
                throw SandboxError.invalidExport("全局函数 \(name) 返回非法 JSON")
            }
            let text = String(cString: cstr)
            JS_FreeCString(ctx, cstr)
            return text
        }
        guard json != "null", let data = json.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // MARK: - FongMi 契约 → 统一模型

    func spiderCategories() async throws -> [MediaCategory] {
        return try await runOnJSQueue { [self] in
            guard let obj = try callGlobalFunction(name: "homeContent", args: "false"),
                  let dict = obj as? [String: Any] else {
                throw SandboxError.invalidExport("homeContent 应返回 {class, filters}")
            }
            var categories: [MediaCategory] = []
            let classes = dict["class"] as? [[String: Any]] ?? []
            let filters = dict["filters"] as? [String: Any] ?? [:]
            for entry in classes {
                guard let tid = FongMiMapper.string(entry["type_id"]) ?? FongMiMapper.number(entry["type_id"]).map(String.init),
                      let name = FongMiMapper.string(entry["type_name"]) else { continue }
                var filterMap: [String: [String]] = [:]
                if let filterList = filters[tid] as? [[String: Any]] {
                    for filter in filterList {
                        guard let key = FongMiMapper.string(filter["key"]) else { continue }
                        let values = (filter["value"] as? [[String: Any]] ?? []).compactMap { FongMiMapper.string($0["n"]) }
                        filterMap[key] = values
                    }
                }
                categories.append(MediaCategory(id: tid, name: name, filters: filterMap))
            }
            return categories
        }
    }

    func spiderCatalog(tid: String, page: Int, extend: String) async throws -> (list: [MediaItem], hasMore: Bool) {
        return try await runOnJSQueue { [self] in
            let args = "\(jsonLiteral(tid)), \(page), false, \(jsonLiteral(extend))"
            guard let obj = try callGlobalFunction(name: "categoryContent", args: args),
                  let dict = obj as? [String: Any] else {
                throw SandboxError.invalidExport("categoryContent 应返回 {list}")
            }
            let list = FongMiMapper.vodList(dict["list"], sourceId: moduleID, siteKey: siteKey ?? "")
            let pagecount = FongMiMapper.number(dict["pagecount"])
            let hasMore = pagecount.map { page < $0 } ?? false
            return (list, hasMore)
        }
    }

    func spiderDetail(id: String) async throws -> MediaDetail {
        return try await runOnJSQueue { [self] in
            let vodID = FongMiMapper.stripSitePrefix(id, siteKey: siteKey ?? "")
            guard let obj = try callGlobalFunction(name: "detailContent", args: jsonLiteral(vodID)),
                  let dict = obj as? [String: Any],
                  let list = dict["list"] as? [[String: Any]],
                  let vod = list.first,
                  let title = FongMiMapper.string(vod["vod_name"])
                      ?? (FongMiMapper.string(vod["vod_id"]) ?? FongMiMapper.number(vod["vod_id"]).map(String.init)) else {
                throw SandboxError.invalidExport("detailContent 应返回 {list:[{vod_id, vod_name, vod_play_from, vod_play_url}]}")
            }
            let rawID = FongMiMapper.string(vod["vod_id"]) ?? vodID
            let item = MediaItem(
                sourceId: moduleID,
                originId: FongMiMapper.makeOriginID(siteKey: siteKey ?? "", originID: rawID),
                title: title,
                cover: FongMiMapper.string(vod["vod_pic"]).flatMap(URL.init(string:)),
                remark: FongMiMapper.string(vod["vod_remarks"]),
                year: FongMiMapper.string(vod["vod_year"]),
                area: FongMiMapper.string(vod["vod_area"]),
                rating: nil
            )
            let lines = FongMiMapper.playLines(
                from: FongMiMapper.string(vod["vod_play_from"]) ?? "",
                urls: FongMiMapper.string(vod["vod_play_url"]) ?? "",
                sourceId: moduleID, siteKey: siteKey ?? "", originID: rawID)
            return MediaDetail(
                item: item,
                description: FongMiMapper.string(vod["vod_content"]),
                actors: FongMiMapper.string(vod["vod_actor"])?.split(separator: ",").map(String.init),
                directors: FongMiMapper.string(vod["vod_director"])?.split(separator: ",").map(String.init),
                lines: lines
            )
        }
    }

    func spiderSearch(keyword: String, page: Int) async throws -> [MediaItem] {
        return try await runOnJSQueue { [self] in
            // 优先 searchContentPage(key, quick, pg)，回退 searchContent(key, quick)
            if let obj = try callGlobalFunction(
                name: "searchContentPage", args: "\(jsonLiteral(keyword)), false, \(page)") {
                return FongMiMapper.vodList((obj as? [String: Any])?["list"], sourceId: moduleID, siteKey: siteKey ?? "")
            }
            guard let obj = try callGlobalFunction(name: "searchContent", args: "\(jsonLiteral(keyword)), false"),
                  let dict = obj as? [String: Any] else {
                throw SandboxError.notImplemented("蜘蛛未实现 searchContent / searchContentPage")
            }
            return FongMiMapper.vodList(dict["list"], sourceId: moduleID, siteKey: siteKey ?? "")
        }
    }

    func spiderHomeVod() async throws -> [MediaItem] {
        return try await runOnJSQueue { [self] in
            guard let obj = try callGlobalFunction(name: "homeVideoContent", args: ""),
                  let dict = obj as? [String: Any] else {
                return []
            }
            return FongMiMapper.vodList(dict["list"], sourceId: moduleID, siteKey: siteKey ?? "")
        }
    }

    func spiderPlayer(flag: String, episodeID: String) async throws -> MediaSource {
        return try await runOnJSQueue { [self] in
            let args = "\(jsonLiteral(flag)), \(jsonLiteral(episodeID)), ''"
            let obj = try callGlobalFunction(name: "playerContent", args: args)
            guard let dict = obj as? [String: Any],
                  FongMiMapper.number(dict["code"]).map({ $0 == 1 }) ?? true else {
                let msg = (obj as? [String: Any]).flatMap { FongMiMapper.string($0["msg"]) } ?? "无结果"
                throw SandboxError.scriptFailure("playerContent 失败：\(msg)")
            }
            let parse = (FongMiMapper.number(dict["parse"]) ?? 0) == 1
            var urlString = FongMiMapper.string(dict["url"]) ?? ""
            let playURL = FongMiMapper.string(dict["playUrl"]) ?? ""
            if urlString.isEmpty {
                guard !playURL.isEmpty else {
                    throw SandboxError.invalidExport("playerContent 未返回可播放 url")
                }
                urlString = playURL + episodeID   // parse=1：解析页 + 播放页地址
            } else if !playURL.isEmpty, !urlString.hasPrefix(playURL),
                      parse || !urlString.lowercased().hasPrefix("http") {
                urlString = playURL + urlString
            }
            if urlString.lowercased().hasPrefix("magnet:") {
                throw SandboxError.scriptFailure("蜘蛛返回磁力链接，请走 BT 引擎播放")
            }
            guard let url = URL(string: urlString) else {
                throw SandboxError.invalidExport("playerContent url 非法：\(urlString)")
            }
            var headers = FongMiMapper.headerMap(dict["header"])
            if headers.isEmpty, let jxHeader = FongMiMapper.string(dict["hdr"]) {
                headers = FongMiMapper.headerMap(jxHeader)
            }
            return MediaSource(
                url: url, headers: headers,
                format: .infer(urlString: urlString),
                needsParse: parse, parserName: parse ? "云解析" : nil,
                title: "\(flag) · 蜘蛛播放"
            )
        }
    }

    // MARK: - JSModuleEngine 方言路由（由 QuickJSEngine 主实现调用）

    func spiderResolveFlagAndID(_ episodeID: String) -> (flag: String, id: String) {
        // Episode.raw 编码 "<flag>@<id>"
        let parts = episodeID.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 { return (String(parts[0]), String(parts[1])) }
        return ("", episodeID)
    }
}

/// QuickJSEngine 的 FongMi 蜘蛛方言标记（loadSpider 后为 .fongmiSpider）。
/// 存储在引擎实例上，随 loadSpider 切换。
extension QuickJSEngine {
    // dialect 属性声明于 QuickJSModuleEngine.swift 主实现
}

/// 统一模块引擎的搜索能力（GuoApp 模块与 FongMi 蜘蛛 / 云桥站点）。
public protocol VodSearchEngine: JSModuleEngine, Sendable {
    func search(keyword: String, page: Int) async throws -> [MediaItem]
}

// MARK: - 蜘蛛脚本加载器

/// 蜘蛛 js 来源解析（S-03）：`js:` 内联 / 远程 `.js` 下载（TTL 磁盘缓存）。
public struct FongMiSpiderLoader: Sendable {
    public let network: WhitelistNetworkClient
    public let cacheRoot: URL
    public var ttl: TimeInterval

    public init(network: WhitelistNetworkClient, cacheRoot: URL, ttl: TimeInterval = 24 * 3600) {
        self.network = network
        self.cacheRoot = cacheRoot
        self.ttl = ttl
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
    }

    public struct Resolved: Sendable {
        public var js: String
        public var baseURL: String?
    }

    public enum SpiderError: Error, LocalizedError {
        case inlineEmpty
        case invalidAPI(String)

        public var errorDescription: String? {
            switch self {
            case .inlineEmpty: return "js: 内联蜘蛛代码为空"
            case .invalidAPI(let api): return "蜘蛛 api 无法识别：\(api)"
            }
        }
    }

    /// 仅读缓存（同步便捷入口用）；未命中返回 nil。
    public func cached(site: FongMiSite) -> Resolved? {
        let api = site.api.trimmingCharacters(in: .whitespacesAndNewlines)
        guard api.lowercased().hasPrefix("js:") || URL(string: api)?.scheme?.lowercased().hasPrefix("http") == true else {
            return nil
        }
        if api.lowercased().hasPrefix("js:") {
            let code = String(api.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Resolved(js: code, baseURL: site.ext)
        }
        let key = SHA256.hex(Data(api.utf8)).prefix(24)
        let cacheFile = cacheRoot.appendingPathComponent("spider-\(key).json")
        guard let data = try? Data(contentsOf: cacheFile),
              let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
              Date().timeIntervalSince(entry.fetchedAt) < ttl else { return nil }
        return Resolved(js: entry.js, baseURL: site.ext)
    }

    struct CacheEntry: Codable {
        var url: String
        var fetchedAt: Date
        var js: String
    }

    /// 解析站点蜘蛛代码。`ext` 若为 http(s) 则作为 baseURL 供 pd() 补全。
    public func resolve(site: FongMiSite, extraHosts: [String] = []) async throws -> Resolved {
        let api = site.api.trimmingCharacters(in: .whitespacesAndNewlines)
        if api.lowercased().hasPrefix("js:") {
            let code = String(api.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SpiderError.inlineEmpty
            }
            return Resolved(js: code, baseURL: site.ext)
        }
        guard let url = URL(string: api), url.scheme?.lowercased().hasPrefix("http") == true else {
            throw SpiderError.invalidAPI(api)
        }
        // 磁盘缓存（按 api 哈希定位）
        let key = SHA256.hex(Data(api.utf8)).prefix(24)
        let cacheFile = cacheRoot.appendingPathComponent("spider-\(key).json")
        if let data = try? Data(contentsOf: cacheFile),
           let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
           Date().timeIntervalSince(entry.fetchedAt) < ttl {
            return Resolved(js: entry.js, baseURL: site.ext)
        }
        let hosts = [url.host].compactMap { $0 } + extraHosts
        let (data, response) = try await network.fetch(url: url, whitelist: HostsWhitelist(hosts: hosts))
        guard (200..<300).contains(response.statusCode) else {
            throw WhitelistError.blockedHost("HTTP \(response.statusCode)")
        }
        guard let js = String(data: data, encoding: .utf8) else {
            throw SandboxError.scriptFailure("蜘蛛 js 非 UTF-8：\(api)")
        }
        let entry = CacheEntry(url: api, fetchedAt: Date(), js: js)
        if let encoded = try? JSONEncoder().encode(entry) {
            try? encoded.write(to: cacheFile, options: .atomic)
        }
        return Resolved(js: js, baseURL: site.ext)
    }
}

// MARK: - FongMi Result 字段映射（蜘蛛 / VodHTTP / 云桥共用）

public enum FongMiMapper {
    public static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    public static func number(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s) { return i }
        return nil
    }

    /// 统一 ID：`<siteKey>:<vodId>`（sourceId 级仍为模块 id，unifiedID 再叠加）
    public static func makeOriginID(siteKey: String, originID: String) -> String {
        if siteKey.isEmpty { return originID }
        return originID.hasPrefix("\(siteKey):") ? originID : "\(siteKey):\(originID)"
    }

    public static func stripSitePrefix(_ id: String, siteKey: String) -> String {
        if siteKey.isEmpty { return id }
        return id.hasPrefix("\(siteKey):") ? String(id.dropFirst(siteKey.count + 1)) : id
    }

    /// CatVod list → MediaItem（vod_id / vod_name / vod_pic / vod_remarks）
    public static func vodList(_ value: Any?, sourceId: String, siteKey: String = "") -> [MediaItem] {
        guard let list = value as? [[String: Any]] else { return [] }
        return list.compactMap { vod in
            guard let vodID = string(vod["vod_id"]) ?? number(vod["vod_id"]).map(String.init),
                  let title = string(vod["vod_name"]) else { return nil }
            let withSite = siteKey.isEmpty ? vodID : makeOriginID(siteKey: siteKey, originID: vodID)
            return MediaItem(
                sourceId: sourceId,
                originId: withSite,
                title: title,
                cover: string(vod["vod_pic"]).flatMap(URL.init(string:)),
                remark: string(vod["vod_remarks"]),
                year: string(vod["vod_year"]),
                area: string(vod["vod_area"])
            )
        }
    }

    /// `vod_play_from`（$$$ 分线路）+ `vod_play_url`（$$$ 分线路；# 分选集；$ 分名/址）
    /// → 线路名 → [Episode]，选集 raw 编码 `<flag>@<id>`。
    public static func playLines(from: String, urls: String, sourceId: String,
                                 siteKey: String, originID: String) -> [String: [Episode]] {
        // components(separatedBy:) 而非 split(separator: "$$$")：后者需 macOS 13+，
        // 高于 Package.swift 的 macOS 12 部署目标；filter 保持 split 省略空段的语义。
        let lineNames = from.components(separatedBy: "$$$").filter { !$0.isEmpty }
        let lineURLs = urls.components(separatedBy: "$$$").filter { !$0.isEmpty }
        guard !lineURLs.isEmpty else { return [:] }
        var lines: [String: [Episode]] = [:]
        for (index, rawLine) in lineURLs.enumerated() {
            let name = index < lineNames.count && !lineNames[index].isEmpty ? lineNames[index] : "线路\(index + 1)"
            var episodes: [Episode] = []
            for piece in rawLine.split(separator: "#") {
                let segs = piece.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                guard segs.count == 2 else { continue }
                let epName = String(segs[0]).trimmingCharacters(in: .whitespaces)
                let epID = String(segs[1]).trimmingCharacters(in: .whitespaces)
                guard !epID.isEmpty else { continue }
                episodes.append(Episode(
                    sourceId: sourceId, originId: makeOriginID(siteKey: siteKey, originID: originID),
                    name: epName.isEmpty ? "播放" : epName,
                    lineName: name,
                    raw: "\(name)@\(epID)"
                ))
            }
            if !episodes.isEmpty { lines[name] = episodes }
        }
        return lines
    }

    /// header 字段：可能是对象，也可能是 JSON 字符串（FongMi 常见形态）
    public static func headerMap(_ value: Any?) -> [String: String] {
        if let dict = value as? [String: String] { return dict }
        if let any = value as? [String: Any] {
            var out: [String: String] = [:]
            for (k, v) in any {
                if let s = v as? String { out[k] = s }
                else if let n = v as? NSNumber { out[k] = n.stringValue }
            }
            return out
        }
        if let text = value as? String,
           let data = text.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) {
            return headerMap(dict)
        }
        return [:]
    }
}
