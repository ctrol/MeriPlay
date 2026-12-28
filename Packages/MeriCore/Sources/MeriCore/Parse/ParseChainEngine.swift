import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - 云解析链（P-09，M3-1）

/// FongMi `parses` 类型语义（与 FongMi/TV 对齐）：
/// - **type 0** 嗅探：加载 `parse.url + 播放页地址` 后截获真实媒体地址。
///   iOS 侧由 App 层 `SniffWebView`（WKWebView JS 注入）执行，MeriCore 只产出计划。
/// - **type 1** JSON 直链：GET `parse.url + 播放页地址` → JSON `{url/url_enc/header}`。
/// - **type 2** 扩展：先按 type 1 取 JSON 直链，失败转嗅探。
public struct ParseChainEngine: Sendable {

    public let network: WhitelistNetworkClient
    /// 按配置顺序尝试的解析规则
    public let parses: [FongMiParse]
    /// 附加白名单域名（模块 hosts / 站点域名）
    public let extraHosts: [String]
    /// 单个解析请求超时（秒）
    public var timeout: Double

    public init(network: WhitelistNetworkClient, parses: [FongMiParse],
                extraHosts: [String] = [], timeout: Double = 8) {
        self.network = network
        self.parses = parses
        self.extraHosts = extraHosts
        self.timeout = timeout
    }

    // MARK: 结果模型

    /// 解析链产出：直链（可直接播放）或嗅探计划（需 WebView）。
    public enum Outcome: Sendable {
        case direct(MediaSource)
        case needsSniff(SniffPlan)
    }

    /// 嗅探计划（Codable 便于跨层传递与测试）：App 层 `SniffWebView` 加载
    /// `loadURL`，注入 JS 捕获命中 `patterns` 的媒体地址后回传。
    public struct SniffPlan: Codable, Hashable, Sendable, Identifiable {
        public var id: URL { loadURL }
        public var loadURL: URL
        public var patterns: [String]
        public var parseName: String
        public var headers: [String: String]
        /// 嗅探页面白名单（parse 域名 + 模块域名）
        public var allowedHosts: [String]

        public init(loadURL: URL, patterns: [String], parseName: String,
                    headers: [String: String], allowedHosts: [String]) {
            self.loadURL = loadURL
            self.patterns = patterns
            self.parseName = parseName
            self.headers = headers
            self.allowedHosts = allowedHosts
        }

        /// 媒体地址命中判定（忽略大小写子串匹配）
        public func matches(_ urlString: String) -> Bool {
            let lower = urlString.lowercased()
            return patterns.contains { lower.contains($0.lowercased()) }
        }
    }

    public enum ParseChainError: Error, LocalizedError {
        case emptyParses
        case invalidPageURL(String)
        case allFailed([String])

        public var errorDescription: String? {
            switch self {
            case .emptyParses: return "该订阅未提供 parses 解析规则"
            case .invalidPageURL(let s): return "播放页地址非法：\(s)"
            case .allFailed(let reasons): return "全部解析规则失败：\(reasons.joined(separator: "；"))"
            }
        }
    }

    // MARK: 主流程

    /// 对 `playerContent` 返回的播放页地址（needsParse=1）跑解析链，按 parses 顺序尝试。
    /// sniff 类规则命中即返回计划（需 App 层 WebView）；JSON 类逐个尝试直到取得直链。
    public func resolve(pageURL: String, pageHeaders: [String: String] = [:]) async throws -> Outcome {
        guard !parses.isEmpty else { throw ParseChainError.emptyParses }
        let link = pageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.lowercased().hasPrefix("http://") || link.lowercased().hasPrefix("https://") else {
            throw ParseChainError.invalidPageURL(link)
        }
        var failures: [String] = []
        for parse in parses {
            switch parse.type {
            case 1:
                if let source = try? await jsonResolve(parse: parse, pageURL: link, pageHeaders: pageHeaders) {
                    return .direct(source)
                }
                failures.append("\(parse.name)（JSON）无直链")
            case 2:
                // 扩展：JSON 失败转嗅探
                if let source = try? await jsonResolve(parse: parse, pageURL: link, pageHeaders: pageHeaders) {
                    return .direct(source)
                }
                failures.append("\(parse.name)（扩展）JSON 无直链，转嗅探")
                return .needsSniff(sniffPlan(parse: parse, pageURL: link, pageHeaders: pageHeaders))
            default:
                // type 0（嗅探）：交 App 层 WebView 执行
                return .needsSniff(sniffPlan(parse: parse, pageURL: link, pageHeaders: pageHeaders))
            }
        }
        throw ParseChainError.allFailed(failures)
    }

    // MARK: JSON 直链（type 1 / 2）

    /// 兼容三种主流 JX 返回：`{url}` / `{url_enc}`（Base64）/ `{data:{url}}`。
    func jsonResolve(parse: FongMiParse, pageURL: String, pageHeaders: [String: String]) async throws -> MediaSource {
        guard let url = URL(string: Self.jxRequestURL(parse.url, pageURL: pageURL)) else {
            throw ParseChainError.invalidPageURL(parse.url)
        }
        let whitelist = HostsWhitelist(hosts: ([url.host].compactMap { $0 } + extraHosts))
        let (data, response) = try await network.fetch(url: url, whitelist: whitelist)
        guard (200..<300).contains(response.statusCode) else {
            throw WhitelistError.blockedHost("解析 HTTP \(response.statusCode)")
        }
        let object = try JSONSerialization.jsonObject(with: data)
        guard let dict = object as? [String: Any] else {
            throw ParseChainError.allFailed(["\(parse.name) 响应非 JSON 对象"])
        }
        let urlString =
            FongMiMapper.string(dict["url"])
            ?? (FongMiMapper.string(dict["url_enc"]).flatMap { Self.base64Decoded($0) })
            ?? ((dict["data"] as? [String: Any]).flatMap { FongMiMapper.string($0["url"]) })
        // 空串 / 同页跳过
        guard let resolved = urlString?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
              resolved.lowercased().hasPrefix("http"),
              resolved != pageURL else {
            throw ParseChainError.allFailed(["\(parse.name) 未返回有效直链"])
        }
        guard resolved.lowercased().hasPrefix("http") else {
            throw ParseChainError.allFailed(["\(parse.name) 直链协议不支持：\(resolved.prefix(24))"])
        }
        var headers = pageHeaders
        headers.merge(FongMiMapper.headerMap(dict["header"])) { current, _ in current }
        return MediaSource(
            url: URL(string: resolved)!,
            headers: headers,
            format: .infer(urlString: resolved),
            needsParse: false,
            parserName: parse.name,
            title: "云解析 · \(parse.name)"
        )
    }

    /// JX 请求地址拼接：parse.url 以 `=`/`?` 结尾直接拼接；
    /// 否则按已有 query 选 `&url=` / `?url=`。
    public static func jxRequestURL(_ parseURL: String, pageURL: String) -> String {
        let trimmed = parseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("=") || trimmed.hasSuffix("?") {
            return trimmed + pageURL
        }
        let separator = trimmed.contains("?") ? "&url=" : "?url="
        return trimmed + separator + pageURL
    }

    /// Base64 兼容解码：URL-safe 字符替换 + 长度补齐。
    public static func base64Decoded(_ text: String) -> String? {
        var s = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - s.count % 4) % 4
        s += String(repeating: "=", count: pad)
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: 嗅探计划（type 0 / 2 回退）

    func sniffPlan(parse: FongMiParse, pageURL: String, pageHeaders: [String: String]) -> SniffPlan {
        let target = Self.jxRequestURL(parse.url, pageURL: pageURL)
        let host = URL(string: target)?.host
        return SniffPlan(
            loadURL: URL(string: target)!,
            patterns: Self.defaultSniffPatterns,
            parseName: parse.name,
            headers: pageHeaders,
            allowedHosts: ([host].compactMap { $0 } + extraHosts)
        )
    }

    /// 默认嗅探特征（子串匹配，忽略大小写）；`parse.ext["sniff"]` 可追加（`;` 分隔）。
    public static let defaultSniffPatterns: [String] = [
        ".m3u8", ".mp4", ".mkv", ".avi", ".flv", ".ts", ".mov", ".webm", ".mp4?"
    ]

    public static func sniffPatterns(ext: [String: String]?) -> [String] {
        var patterns = defaultSniffPatterns
        if let extra = ext?["sniff"] {
            patterns += extra.components(separatedBy: ";").map { $0.trimmingCharacters(in: CharacterSet.whitespaces) }
        }
        return patterns
    }
}
