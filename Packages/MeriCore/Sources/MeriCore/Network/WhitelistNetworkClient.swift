import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 拦截与请求日志（S-10 / S-11 诊断台数据源）。脱敏：只记录域名与动作，不记录查询串。
public final class InterceptionLog: @unchecked Sendable {
    public struct Entry: Codable, Identifiable, Sendable {
        public var id: UUID = UUID()
        public var date: Date
        public var host: String
        public var allowed: Bool
        public var reason: String?

        init(date: Date, host: String, allowed: Bool, reason: String?) {
            self.date = date; self.host = host; self.allowed = allowed; self.reason = reason
        }
    }

    private var entries: [Entry] = []
    private let lock = NSLock()
    /// 内存上限，FIFO 淘汰
    private let capacity = 500

    public init() {}

    public func record(host: String, allowed: Bool, reason: String?) {
        lock.lock()
        entries.append(Entry(date: Date(), host: host, allowed: allowed, reason: reason))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        lock.unlock()
    }

    public func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func blockedCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { !$0.allowed }.count
    }

    public func allowedCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { $0.allowed }.count
    }

    public func clear() {
        lock.lock()
        entries = []
        lock.unlock()
    }
}

/// 统一网络层（S-06）：URLSession + 域名白名单 + 请求头注入。
/// JS 沙箱（host.get/post）与此同层过滤；可注入 session 与时间源以支持离线单测。
public final class WhitelistNetworkClient: @unchecked Sendable {
    public struct Policy: Sendable {
        /// 全局严格白名单开关（S-11）
        public var strictWhitelist: Bool
        public var extraHeaders: [String: String]
        public var timeout: TimeInterval

        public init(strictWhitelist: Bool = true, extraHeaders: [String: String] = [:], timeout: TimeInterval = 20) {
            self.strictWhitelist = strictWhitelist
            self.extraHeaders = extraHeaders
            self.timeout = timeout
        }
    }

    public let log: InterceptionLog
    public private(set) var policy: Policy
    let session: URLSession

    public init(policy: Policy = Policy(), session: URLSession? = nil, log: InterceptionLog = InterceptionLog()) {
        self.policy = policy
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = policy.timeout
            #if canImport(Darwin)
            config.waitsForConnectivity = false
            #endif
            self.session = URLSession(configuration: config)
        }
        self.log = log
    }

    public func update(policy newPolicy: Policy) {
        self.policy = newPolicy
    }

    /// 构建请求：白名单校验 → 头注入。被拦截抛 WhitelistError。
    public func makeRequest(url: URL, method: String = "GET",
                            headers: [String: String] = [:],
                            whitelist: HostsWhitelist? = nil,
                            body: Data? = nil) throws -> URLRequest {
        if policy.strictWhitelist, let whitelist {
            switch whitelist.check(url: url) {
            case .success:
                log.record(host: url.host ?? "?", allowed: true, reason: nil)
            case .failure(let error):
                log.record(host: url.host ?? "?", allowed: false, reason: error.message)
                throw error
            }
        } else if let whitelist {
            // 非严格模式：仍记录但不拦截
            let allowed = whitelist.allows(host: url.host ?? "")
            log.record(host: url.host ?? "?", allowed: allowed, reason: allowed ? nil : "非严格模式放行")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = policy.timeout
        var headers = headers
        headers["User-Agent"] = headers["User-Agent"] ?? "MeriPlay/1.0 (iOS; Sideloaded)"
        for (key, value) in policy.extraHeaders {
            headers[key] = value
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    public func fetch(url: URL, method: String = "GET",
                      headers: [String: String] = [:],
                      whitelist: HostsWhitelist? = nil) async throws -> (data: Data, response: HTTPURLResponse) {
        let request = try makeRequest(url: url, method: method, headers: headers, whitelist: whitelist)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    public func fetchJSON(url: URL, method: String = "GET",
                          headers: [String: String] = [:],
                          whitelist: HostsWhitelist? = nil) async throws -> [String: Any] {
        let (data, _) = try await fetch(url: url, method: method, headers: headers, whitelist: whitelist)
        return try JSONC.parseObject(String(data: data, encoding: .utf8) ?? "")
    }
}
