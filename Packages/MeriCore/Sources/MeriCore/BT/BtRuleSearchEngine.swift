import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - BtRuleParser v1 执行引擎（T-05，M3-2）

/// BT 模块声明式搜索规则执行：`bt-manifest.json` 的 `search.url / page / selectors`
/// → 拉取搜索页 HTML → `MiniHTML` 选择器抽取 → `MagnetResult`。
/// 与 GuoApp 模块为独立来源：无脚本，规则在 Swift 编译期解析（§3.2）。
public struct BtRuleSearchEngine: Sendable {

    public let network: WhitelistNetworkClient
    public let moduleID: String
    public let hosts: [String]
    public let rule: BTSearchRule
    /// 单次搜索超时（秒）
    public var timeout: Double

    public init(network: WhitelistNetworkClient, module: SourceModule, timeout: Double = 8) {
        self.network = network
        self.moduleID = module.id
        self.hosts = module.hosts
        self.rule = module.btSearch ?? BTSearchRule(url: "")
        self.timeout = timeout
    }

    public enum BtRuleError: Error, LocalizedError {
        case missingRule
        case invalidURL(String)
        case missingRowSelector
        case emptyResult(String)

        public var errorDescription: String? {
            switch self {
            case .missingRule: return "BT 模块未声明 search 规则"
            case .invalidURL(let s): return "搜索地址非法：\(s)"
            case .missingRowSelector: return "selectors 缺少 row 字段"
            case .emptyResult(let u): return "搜索页无结果行：\(u)"
            }
        }
    }

    // MARK: 搜索

    /// 关键词搜索（磁力站 HTML 规则）。page 从 1 开始。
    public func search(keyword: String, page: Int = 1) async throws -> [MagnetResult] {
        guard !rule.url.isEmpty else { throw BtRuleError.missingRule }
        guard let rows = rule.selectors["row"], !rows.isEmpty else {
            throw BtRuleError.missingRowSelector
        }
        let urlText = Self.searchURL(rule: rule, keyword: keyword, page: page)
        guard let url = URL(string: urlText) else {
            throw BtRuleError.invalidURL(urlText)
        }
        let whitelist = HostsWhitelist(hosts: ([url.host].compactMap { $0 } + hosts))
        let (data, response) = try await network.fetch(url: url, whitelist: whitelist)
        guard (200..<300).contains(response.statusCode) else {
            throw WhitelistError.blockedHost("BT 搜索 HTTP \(response.statusCode)")
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw BtRuleError.invalidURL("响应非文本")
        }
        let results = Self.parseResults(html: html, rule: rule)
        guard !results.isEmpty else {
            throw BtRuleError.emptyResult(urlText)
        }
        return results
    }

    /// 搜索地址模板：`{keyword}` 替换（URL 编码）；`page > 1` 且声明 `page` 模板时追加 `{page}`。
    public static func searchURL(rule: BTSearchRule, keyword: String, page: Int) -> String {
        var url = rule.url.replacingOccurrences(
            of: "{keyword}",
            with: keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword)
        if page > 1, let pageTemplate = rule.page, !pageTemplate.isEmpty {
            url += pageTemplate.replacingOccurrences(of: "{page}", with: "\(page)")
        }
        return url
    }

    // MARK: HTML 解析

    /// 规则 → MagnetResult。磁力缺失时回退行内正则扫描。
    public static func parseResults(html: String, rule: BTSearchRule) -> [MagnetResult] {
        guard let rowSelector = rule.selectors["row"], !rowSelector.isEmpty else { return [] }
        let root = MiniHTML.parse(html)
        let rows = MiniHTML.select(root, rowSelector)
        var out: [MagnetResult] = []
        for row in rows {
            let title = extractText(from: row, selector: rule.selectors["title"])
            let magnet = extractAttr(from: row, selector: rule.selectors["magnet"], attr: "href")
                ?? Self.firstMagnet(in: MiniHTML.outerOf(row))
            guard let magnetURL = magnet.flatMap(URL.init(string:)),
                  magnetURL.scheme?.lowercased() == "magnet" else { continue }
            guard let title, !title.isEmpty else { continue }

            let sizeText = extractText(from: row, selector: rule.selectors["size"])
            let seedsText = extractText(from: row, selector: rule.selectors["seeds"])
            let torrent = extractAttr(from: row, selector: rule.selectors["torrent"], attr: "href")

            out.append(MagnetResult(
                title: title,
                size: sizeText.flatMap(Self.parseSize) ?? 0,
                seeds: seedsText.flatMap(Self.parseCount) ?? 0,
                peers: 0,
                magnet: magnetURL,
                torrentURL: torrent.flatMap { URL(string: joinURL($0, base: rule.url)) },
                publishedAt: nil
            ))
        }
        return out
    }

    // MARK: 选择器取值

    /// 文本取值：`&&` 链选择器，末段 `Text` 兼容。
    static func extractText(from row: MiniHTML.Node, selector: String?) -> String? {
        guard var chain = selector?.trimmingCharacters(in: .whitespaces), !chain.isEmpty else { return nil }
        if chain.lowercased().hasSuffix("&&text") {
            chain = String(chain.dropLast("&&Text".count))
        } else if chain.lowercased().hasSuffix("text") {
            chain = String(chain.dropLast(4))
        }
        guard let node = MiniHTML.select(row, chain).first else { return nil }
        return MiniHTML.textOf(node)
    }

    /// 属性取值：末段 `@attr`（如 `a.magnet@href`）；无 `@` 时取指定 attr。
    static func extractAttr(from row: MiniHTML.Node, selector: String?, attr fallbackAttr: String) -> String? {
        guard var chain = selector?.trimmingCharacters(in: .whitespaces), !chain.isEmpty else { return nil }
        var attrName = fallbackAttr
        if let at = chain.range(of: "@", options: .backwards) {
            attrName = String(chain[at.upperBound...])
            chain = String(chain[..<at.lowerBound])
        }
        guard let node = MiniHTML.select(row, chain).first else { return nil }
        return MiniHTML.attr(node, attrName)
    }

    // MARK: 兜底与解析辅助

    /// 行内磁力正则兜底（magnet:?xt=urn:btih:32/40 位）
    public static func firstMagnet(in html: String) -> String? {
        guard let range = html.range(
            of: "magnet:\\?xt=urn:btih:[0-9a-zA-Z]{32,40}",
            options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(html[range])
    }

    /// 相对地址补全（基于搜索页 URL）
    public static func joinURL(_ rel: String, base: String) -> String {
        if rel.lowercased().hasPrefix("http://") || rel.lowercased().hasPrefix("https://") { return rel }
        if let baseURL = URL(string: base),
           let resolved = URL(string: rel, relativeTo: baseURL)?.absoluteURL.absoluteString {
            return resolved
        }
        return rel
    }

    /// "1.24 GB" / "856 MB" / "700.5 KB" → 字节数；纯数字按字节；无法识别返回 nil
    public static func parseSize(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let re = try! NSRegularExpression(
            pattern: "([0-9.]+)\\s*(TB|GB|MB|KB|B|TIB|GIB|MIB|KIB)",
            options: [.caseInsensitive])
        guard let m = re.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else {
            let digits = trimmed.compactMap { $0.isNumber ? $0 : nil }
            return digits.isEmpty ? nil : Int64(String(digits))
        }
        guard let numRange = Range(m.range(at: 1), in: trimmed),
              let unitRange = Range(m.range(at: 2), in: trimmed),
              let value = Double(trimmed[numRange]) else { return nil }
        switch trimmed[unitRange].uppercased() {
        case "TB", "TIB": return Int64(value * 1024 * 1024 * 1024 * 1024)
        case "GB", "GIB": return Int64(value * 1024 * 1024 * 1024)
        case "MB", "MIB": return Int64(value * 1024 * 1024)
        case "KB", "KIB": return Int64(value * 1024)
        case "B": return Int64(value)
        default: return nil
        }
    }

    /// "123" / "1,234" / "12 种子" → 数量
    public static func parseCount(_ text: String) -> Int? {
        let digits = text.compactMap { $0.isNumber ? $0 : nil }
        guard !digits.isEmpty else { return nil }
        return Int(String(digits))
    }
}
