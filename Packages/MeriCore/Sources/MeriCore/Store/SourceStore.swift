import Foundation

/// 全局设置（S-11 / U-07 / P-11 / T-06）：JSON 持久化，全部字段有默认安全值。
public struct AppSettings: Codable, Equatable, Sendable {
    // 权限与域名
    public var strictWhitelist: Bool = true     // 严格域名白名单
    public var importReview: Bool = true        // 导入前权限审核
    public var adultAllowed: Bool = false       // 限制级，默认禁用 + 二次确认
    public var revokedHosts: [String: String] = [:]   // host → 撤销原因（S-11 逐域名撤销）

    // 播放
    public var enginePreference: EnginePreference = .auto
    public var defaultRate: Float = 1.0
    public var coverBlur: Bool = false
    public var incognito: Bool = false

    // 外观
    public var darkMode: Bool = true

    // BT
    public var btAllowed: Bool = false          // 「仅授权内容」确认
    public var dhtEnabled: Bool = true
    public var uploadLimitKBps: Int = 512

    // 云桥（S-08，M2-5）：用户自建服务端，App 仅消费 CatVod Result
    public var cloudBridge: CloudBridgeConfig? = nil

    // 搜索历史（M4-3，无痕模式不写入）
    public var searchHistory: [String] = []

    // 模块在线目录（S-09，M5-1）：用户自配置 JSON 目录地址，默认不启用
    public var catalogURL: String? = nil

    public init() {}
}

/// JSON 原子写入的通用文件存储（iOS 15.5 兼容，替代 SwiftData）。
public final class JSONFileStore: @unchecked Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func save<T: Encodable>(_ value: T, to file: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(file), options: .atomic)
    }

    public func load<T: Decodable>(_ type: T.Type, from file: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}

/// 来源注册表（S-04）：四类来源统一启停管理。
public final class SourceStore: @unchecked Sendable {
    private let store: JSONFileStore
    private let lock = NSLock()
    private var modules: [SourceModule] = []

    public static let localModuleID = "local"
    /// 本地能力：常驻不可卸载（灰色）
    let localModule = SourceModule(
        id: "local", name: "本地能力", version: "1.0",
        origin: .local, kind: .bt,
        hosts: [], enabled: true, available: true,
        compatibilityBadge: "magnet: / .torrent",
        engine: .builtin
    )

    public init(store: JSONFileStore) {
        self.store = store
        lock.lock()
        if let saved: [SourceModule] = store.load([SourceModule].self, from: "modules.json") {
            modules = saved
        }
        if !modules.contains(where: { $0.id == Self.localModuleID }) {
            modules.append(localModule)
        }
        lock.unlock()
    }

    public func all() -> [SourceModule] {
        lock.lock()
        defer { lock.unlock() }
        return modules
    }

    public func module(id: String) -> SourceModule? {
        lock.lock()
        defer { lock.unlock() }
        return modules.first { $0.id == id }
    }

    /// 添加或更新模块（同 id 升级版本保留启用状态）
    public func upsert(_ module: SourceModule) {
        lock.lock()
        defer { lock.unlock() }
        if let index = modules.firstIndex(where: { $0.id == module.id }) {
            var updated = module
            updated.enabled = modules[index].enabled && module.available
            modules[index] = updated
        } else {
            modules.append(module)
        }
        persistLocked()
    }

    public func setEnabled(_ enabled: Bool, moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = modules.firstIndex(where: { $0.id == moduleID }) else { return }
        // 不可用模块禁止启用；撤销域名同步停用依赖站点（S-11）
        modules[index].enabled = enabled && modules[index].available
        persistLocked()
    }

    public func remove(moduleID: String) {
        guard moduleID != Self.localModuleID else { return }
        lock.lock()
        defer { lock.unlock() }
        modules.removeAll { $0.id == moduleID }
        persistLocked()
    }

    func persistLocked() {
        store.save(modules, to: "modules.json")
    }

    /// 来源统计（站源中心顶部四类数量）
    public func counts() -> [OriginType: (total: Int, enabled: Int)] {
        var out: [OriginType: (Int, Int)] = [:]
        for origin in OriginType.allCases {
            let list = all().filter { $0.origin == origin }
            out[origin] = (list.count, list.filter { $0.enabled }.count)
        }
        return out
    }
}
