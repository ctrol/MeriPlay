import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// QuickJS-NG 宿主桥接接口（S-12 / §3.2 host.* 能力表）。
/// M2 由 QuickJS C 桥接层把 JS 侧 `host.*` 调用映射到该协议；
/// Swift 宿主实现负责：白名单网络 / 模块私有 KV / TTL 缓存 / 加解密 / 脱敏日志。
public protocol HostBridgeProtocol: AnyObject {
    /// host.get / host.post：唯一网络出口（白名单在 WhitelistNetworkClient 内校验）
    func fetch(url: URL, method: String, headers: [String: String], body: Data?) async throws -> Data
    /// host.fetch（真实 GuoApp）：需要 HTTP 状态码与响应头
    func fetchResponse(url: URL, method: String, headers: [String: String], body: Data?) async throws -> (status: Int, headers: [String: String], data: Data)
    /// host.getLocalStorage / setLocalStorage：按 sourceId 隔离的 KV
    func localStorageGet(key: String) -> String?
    func localStorageSet(key: String, value: String)
    /// host.getCache / setCache：带 TTL 的响应缓存
    func cacheGet(key: String) -> Data?
    func cacheSet(key: String, value: Data, ttl: TimeInterval)
    /// host.base64 / host.sha / host.aes
    func base64Encode(_ input: Data) -> String
    func base64Decode(_ input: String) -> Data?
    func sha256Hex(_ input: Data) -> String
    /// host.log：诊断台可查的脱敏模块日志
    func log(_ message: String)
}

public extension HostBridgeProtocol {
    func fetchResponse(url: URL, method: String, headers: [String: String], body: Data?) async throws -> (status: Int, headers: [String: String], data: Data) {
        let data = try await fetch(url: url, method: method, headers: headers, body: body)
        return (200, [:], data)
    }
}

/// 默认实现：白名单网络 + 文件存储 + TTL 缓存（内存版，M2 可替换磁盘缓存）。
public final class DefaultHostBridge: HostBridgeProtocol, @unchecked Sendable {
    public let sourceID: String
    public let network: WhitelistNetworkClient
    public let whitelist: HostsWhitelist
    let storageRoot: URL

    private let storageLock = NSLock()
    private var memoryStorage: [String: String] = [:]

    public struct CacheEntry: Sendable {
        let value: Data
        let expireAt: Date
    }

    private var cache: [String: CacheEntry] = [:]
    public private(set) var logLines: [String] = []

    public init(sourceID: String, hosts: [String], network: WhitelistNetworkClient, storageRoot: URL) {
        self.sourceID = sourceID
        self.network = network
        self.whitelist = HostsWhitelist(hosts: hosts)
        self.storageRoot = storageRoot
        try? FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        loadPersistentStorage()
    }

    // MARK: - 网络（唯一出口）

    public func fetch(url: URL, method: String, headers: [String: String], body: Data?) async throws -> Data {
        let request = try network.makeRequest(
            url: url, method: method,
            headers: headers,
            whitelist: whitelist,
            body: body
        )
        let (data, _) = try await network.session.data(for: request)
        return data
    }

    public func fetchResponse(url: URL, method: String, headers: [String: String], body: Data?) async throws -> (status: Int, headers: [String: String], data: Data) {
        let request = try network.makeRequest(
            url: url, method: method,
            headers: headers,
            whitelist: whitelist,
            body: body
        )
        let (data, response) = try await network.session.data(for: request)
        let http = response as? HTTPURLResponse
        var responseHeaders: [String: String] = [:]
        if let http {
            for (key, value) in http.allHeaderFields {
                responseHeaders[String(describing: key)] = String(describing: value)
            }
        }
        return (http?.statusCode ?? 200, responseHeaders, data)
    }

    // MARK: - 模块私有 KV（按 sourceId 隔离）

    public func localStorageGet(key: String) -> String? {
        storageLock.lock()
        defer { storageLock.unlock() }
        return memoryStorage[key]
    }

    public func localStorageSet(key: String, value: String) {
        storageLock.lock()
        memoryStorage[key] = value
        let snapshot = memoryStorage
        storageLock.unlock()
        persist(snapshot)
    }

    func loadPersistentStorage() {
        let file = storageRoot.appendingPathComponent("\(sourceID).kv.json")
        guard let data = try? Data(contentsOf: file),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        storageLock.lock()
        memoryStorage = dict
        storageLock.unlock()
    }

    func persist(_ dict: [String: String]) {
        let file = storageRoot.appendingPathComponent("\(sourceID).kv.json")
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - TTL 缓存

    public func cacheGet(key: String) -> Data? {
        storageLock.lock()
        defer { storageLock.unlock() }
        guard let entry = cache[key], entry.expireAt > Date() else { return nil }
        return entry.value
    }

    public func cacheSet(key: String, value: Data, ttl: TimeInterval) {
        storageLock.lock()
        defer { storageLock.unlock() }
        cache[key] = CacheEntry(value: value, expireAt: Date().addingTimeInterval(ttl))
    }

    // MARK: - 加解密

    public func base64Encode(_ input: Data) -> String {
        input.base64EncodedString()
    }

    public func base64Decode(_ input: String) -> Data? {
        Data(base64Encoded: input)
    }

    public func sha256Hex(_ input: Data) -> String {
        SHA256.hex(input)
    }

    // MARK: - 日志（脱敏：仅入诊断台，不外发）

    public func log(_ message: String) {
        storageLock.lock()
        logLines.append(message)
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
        storageLock.unlock()
    }
}
