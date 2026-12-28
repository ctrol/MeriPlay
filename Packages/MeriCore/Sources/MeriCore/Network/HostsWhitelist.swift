import Foundation

/// 域名白名单（S-07 / S-11）：精确匹配 + 子域匹配。
/// JS 模块的所有请求经此校验，白名单外一律拦截并计入统计。
public struct HostsWhitelist: Sendable {
    public let allowedHosts: Set<String>

    public init(hosts: [String]) {
        self.allowedHosts = Set(hosts.map { Self.normalize($0) }.filter { !$0.isEmpty })
    }

    /// 归一化：小写、去端口、去路径、去 `*.` 前缀（v1 只支持精确 + 子域）
    public static func normalize(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: .whitespaces)
        if let schemeRange = h.range(of: "://") {
            h = String(h[schemeRange.upperBound...])
        }
        if let slashIndex = h.firstIndex(of: "/") {
            h = String(h[..<slashIndex])
        }
        if let colonIndex = h.firstIndex(of: ":") {
            h = String(h[..<colonIndex])
        }
        if h.hasPrefix("*.") {
            h = String(h.dropFirst(2))
        }
        return h
    }

    public func allows(host rawHost: String) -> Bool {
        let host = Self.normalize(rawHost)
        guard !host.isEmpty else { return false }
        if allowedHosts.contains(host) { return true }
        // 子域匹配：a.example.org → example.org
        var parent = host
        while let dot = parent.firstIndex(of: ".") {
            parent = String(parent[dot...].dropFirst())
            if allowedHosts.contains(parent) { return true }
        }
        return false
    }

    /// 校验 URL；拦截时返回 nil 并给出原因
    public func check(url: URL) -> Result<URL, WhitelistError> {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return .failure(.blockedScheme(url.scheme ?? "?"))
        }
        guard let host = url.host, allows(host: host) else {
            return .failure(.blockedHost(url.host ?? "?"))
        }
        return .success(url)
    }
}

public enum WhitelistError: Error, Equatable {
    case blockedHost(String)
    case blockedScheme(String)

    public var message: String {
        switch self {
        case .blockedHost(let h): return "已拦截白名单外域名：\(h)"
        case .blockedScheme(let s): return "已拦截非 http(s) 协议：\(s)"
        }
    }
}
