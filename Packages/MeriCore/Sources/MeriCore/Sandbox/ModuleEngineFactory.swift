import Foundation

/// 模块执行引擎工厂（§3.2 引擎判定 → 实例化）：
/// - `quickjsSandbox`：读取安装目录的 manifest.json + main.js → QuickJSEngine（经上下文池）
/// - `nativeDeclared`：GuoAppManifest → NativeDeclaredEngine（编译期解析器）
/// - `builtin`：本地能力，无清单，直接返回错误（BT 走 TorrentEngine）
public final class ModuleEngineFactory: @unchecked Sendable {
    public let network: WhitelistNetworkClient
    public let modulesRoot: URL
    /// kv / 缓存存储根目录（App Documents/store/bridges）
    public let bridgeRoot: URL
    /// 云桥配置（S-08，用户自建）；nil 时 needCloudBridge 站点拒绝创建引擎
    public var cloudBridgeConfig: CloudBridgeConfig?
    /// FongMi 订阅来源模块 → 站点 key 的蜘蛛缓存根目录
    var spiderCacheRoot: URL { bridgeRoot.appendingPathComponent("spiders", isDirectory: true) }
    /// bridge 按模块复用：host.cacheSet 的 PoW Cookie / 域名缓存都在 bridge 里，
    /// 每次 engine(for:) 新建 bridge 会把缓存清零，真实模块每次 reload 都要
    /// 全量域名轮换 + 重新解 PoW（慢且易超时），并发 reload 还会中途换桥。
    private let bridgeLock = NSLock()
    private var bridges: [String: DefaultHostBridge] = [:]

    func bridge(sourceID: String, hosts: [String]) -> DefaultHostBridge {
        bridgeLock.lock()
        defer { bridgeLock.unlock() }
        if let existing = bridges[sourceID] { return existing }
        let created = DefaultHostBridge(
            sourceID: sourceID, hosts: hosts, network: network, storageRoot: bridgeRoot)
        bridges[sourceID] = created
        return created
    }

    public init(network: WhitelistNetworkClient, modulesRoot: URL, bridgeRoot: URL,
                cloudBridgeConfig: CloudBridgeConfig? = nil) {
        self.network = network
        self.modulesRoot = modulesRoot
        self.bridgeRoot = bridgeRoot
        self.cloudBridgeConfig = cloudBridgeConfig
    }

    public enum EngineError: Error, LocalizedError, Equatable {
        case notInstalled(String)
        case builtinModule
        case unsupported(ModuleEngine)
        case bridgeNotConfigured(String)
        case siteNotFound(String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled(let id): return "模块未安装或文件缺失：\(id)"
            case .builtinModule: return "本地能力不走站源引擎（请使用磁力/种子入口）"
            case .unsupported(let e): return "该引擎类型不由此工厂创建：\(e.rawValue)"
            case .bridgeNotConfigured(let id): return "站点 \(id) 需云桥：请先配置自部署云桥服务地址"
            case .siteNotFound(let key): return "站点不存在或已下架：\(key)"
            }
        }
    }

    public func engine(for module: SourceModule,
                       breadcrumbs: CrashBreadcrumbStore? = nil) throws -> JSModuleEngine {
        switch module.engine {
        case .builtin:
            throw EngineError.builtinModule
        case .cloudBridge:
            // FongMi 订阅模块：sites 内首个 needCloudBridge 站点走云桥
            if let site = module.sites?.first(where: { $0.engine == .needCloudBridge }) {
                return try cloudBridgeEngine(site: site, module: module)
            }
            throw EngineError.bridgeNotConfigured(module.id)
        case .nativeDeclared:
            // FongMi 订阅导入后 engine 标记为 nativeDeclared，实际按 sites 分流
            if module.origin == .fongmi, let sites = module.sites, !sites.isEmpty {
                return try fongmiEngineSync(for: module, siteKey: nil)
            }
            return try nativeEngine(for: module)
        case .quickjsSandbox:
            return try quickJSEngine(for: module, breadcrumbs: breadcrumbs)
        }
    }

    // MARK: - FongMi 站点引擎（M2-4 / M2-5）

    /// FongMi 订阅模块 → 指定站点引擎；siteKey 为 nil 时取首个启用站点。
    public func fongmiEngine(for module: SourceModule, siteKey: String?) async throws -> JSModuleEngine {
        let site = try resolveSite(for: module, siteKey: siteKey)
        switch site.engine {
        case .vodHTTP:
            return FongMiVodHTTPEngine(site: site, moduleID: module.id, network: network)
        case .jsSpider:
            return try await spiderEngine(for: site, module: module)
        case .needCloudBridge:
            return try cloudBridgeEngine(site: site, module: module)
        case .incompatible:
            throw EngineError.siteNotFound(site.key)
        }
    }

    /// 同步便捷入口（默认首个启用站点；蜘蛛需网络下载，未缓存时抛错）。
    public func fongmiEngineSync(for module: SourceModule, siteKey: String?) throws -> JSModuleEngine {
        let site = try resolveSite(for: module, siteKey: siteKey)
        switch site.engine {
        case .vodHTTP:
            return FongMiVodHTTPEngine(site: site, moduleID: module.id, network: network)
        case .jsSpider:
            let cached = spiderLoader().cached(site: site)
            guard let cached else { throw EngineError.notInstalled(site.key) }
            return try assembleSpiderEngine(site: site, module: module, spider: cached)
        case .needCloudBridge:
            return try cloudBridgeEngine(site: site, module: module)
        case .incompatible:
            throw EngineError.siteNotFound(site.key)
        }
    }

    func resolveSite(for module: SourceModule, siteKey: String?) throws -> FongMiSite {
        guard let sites = module.sites, !sites.isEmpty else {
            throw EngineError.notInstalled(module.id)
        }
        if let siteKey {
            guard let site = sites.first(where: { $0.key == siteKey }) else {
                throw EngineError.siteNotFound(siteKey)
            }
            return site
        }
        guard let site = sites.first(where: { $0.enabled }) ?? sites.first else {
            throw EngineError.notInstalled(module.id)
        }
        return site
    }

    func spiderLoader() -> FongMiSpiderLoader {
        FongMiSpiderLoader(network: network, cacheRoot: spiderCacheRoot)
    }

    /// 蜘蛛站点引擎：解析蜘蛛代码（缓存优先，未命中则网络下载）→ 沙箱执行。
    public func spiderEngine(for site: FongMiSite, module: SourceModule) async throws -> JSModuleEngine {
        let apiHost = URL(string: site.api)?.host
        let extraHosts = module.hosts.filter { $0 != (apiHost ?? "") }
        let spider = try await spiderLoader().resolve(site: site, extraHosts: extraHosts)
        return try assembleSpiderEngine(site: site, module: module, spider: spider)
    }

    func assembleSpiderEngine(site: FongMiSite, module: SourceModule, spider: FongMiSpiderLoader.Resolved) throws -> JSModuleEngine {
        let poolModuleID = "fongmi.\(module.id)::\(site.key)"
        let apiHost = URL(string: site.api)?.host
        let extHost = site.ext.flatMap { URL(string: $0)?.host }
        let bridgeHosts = [apiHost, extHost].compactMap { $0 }
        let bridge = bridge(sourceID: poolModuleID, hosts: Array(Set(bridgeHosts)))
        let runtime = try QuickJSContextPool.shared.acquire(moduleID: poolModuleID) { id in
            QuickJSEngine(moduleID: id)
        }
        runtime.installBridge(bridge)
        guard let engine = runtime as? QuickJSEngine else {
            throw SandboxError.scriptFailure("上下文池返回了非 QuickJS 引擎实例")
        }
        engine.siteKey = site.key
        try engine.loadSpider(spiderJS: spider.js, ext: site.ext, baseURL: spider.baseURL)
        return engine
    }

    /// JAR 站点（csp_*）→ 云桥客户端引擎；未配置云桥则明确报错（§3.4）。
    public func cloudBridgeEngine(site: FongMiSite, module: SourceModule) throws -> JSModuleEngine {
        guard let config = cloudBridgeConfig, !config.serverURL.isEmpty else {
            throw EngineError.bridgeNotConfigured(site.key)
        }
        return CloudBridgeEngine(site: site, moduleID: module.id, config: config, network: network)
    }

    // MARK: - BT 模块搜索引擎（M3-2，BtRuleParser v1）

    /// BT 模块 → 声明式磁力搜索引擎（无脚本，Swift 编译期规则）。
    public func btSearchEngine(for module: SourceModule) throws -> BtRuleSearchEngine {
        guard module.origin == .bt, let rule = module.btSearch, !rule.url.isEmpty else {
            throw EngineError.unsupported(module.engine)
        }
        return BtRuleSearchEngine(network: network, module: module)
    }

    // MARK: - 云解析链（M3-1，P-09）

    /// FongMi 订阅模块的 `parses` 解析链；无 parses 返回 nil（播放页地址无法解析）。
    public func parseChain(for module: SourceModule) -> ParseChainEngine? {
        guard let parses = module.parses, !parses.isEmpty else { return nil }
        let parseHosts = parses.compactMap { URL(string: $0.url)?.host }
        return ParseChainEngine(network: network, parses: parses, extraHosts: module.hosts + parseHosts)
    }


    func nativeEngine(for module: SourceModule) throws -> JSModuleEngine {
        let dir = modulesRoot.appendingPathComponent(module.id, isDirectory: true)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw EngineError.notInstalled(module.id)
        }
        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(GuoAppManifest.self, from: data)
        return NativeDeclaredEngine(
            module: module, manifest: manifest,
            network: network, storageRoot: bridgeRoot
        )
    }

    /// 读取已安装 GuoApp 模块的 manifest + main.js 原文。
    func moduleFiles(for module: SourceModule) throws -> (manifestJSON: String, mainJS: String) {
        let dir = modulesRoot.appendingPathComponent(module.id, isDirectory: true)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let mainJSURL = dir.appendingPathComponent("main.js")
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              FileManager.default.fileExists(atPath: mainJSURL.path) else {
            throw EngineError.notInstalled(module.id)
        }
        let manifestData = try Data(contentsOf: manifestURL)
        let mainJSData = try Data(contentsOf: mainJSURL)
        guard let mainJS = String(data: mainJSData, encoding: .utf8),
              let manifestJSON = String(data: manifestData, encoding: .utf8) else {
            throw SandboxError.scriptFailure("manifest.json / main.js 非 UTF-8")
        }
        return (manifestJSON, mainJS)
    }

    /// 启用前隔离预检（崩溃循环止血）：用独立引擎实例（不进上下文池、
    /// 不污染已启用状态）在后台完整 loadModule + categories，
    /// 成功才允许真正启用并设为当前源。预检失败抛错，调用方保持停用。
    /// 非 QuickJS 模块无脚本执行风险，直接通过。
    public func preflight(module: SourceModule,
                          breadcrumbs: CrashBreadcrumbStore? = nil) async throws {
        guard module.engine == .quickjsSandbox else { return }
        let files = try moduleFiles(for: module)
        breadcrumbs?.record(step: "preflight.files.loaded", detail: module.id)
        let bridge = bridge(sourceID: module.id, hosts: module.hosts)
        breadcrumbs?.record(step: "preflight.bridge.ready", detail: module.id)
        let engine = QuickJSEngine(moduleID: module.id)
        breadcrumbs?.record(step: "preflight.engine.init", detail: module.id)
        if let breadcrumbs {
            engine.setBreadcrumbHandler { step in
                breadcrumbs.record(step: step, detail: module.id)
            }
        }
        engine.installBridge(bridge)
        defer { engine.destroy() }
        try engine.loadModule(mainJS: files.mainJS, manifestJSON: files.manifestJSON)
        breadcrumbs?.record(step: "preflight.categories.start", detail: module.id)
        _ = try await engine.categories()
        breadcrumbs?.record(step: "preflight.categories.done", detail: module.id)
        breadcrumbs?.record(step: "preflight.done", detail: module.id)
    }

    func quickJSEngine(for module: SourceModule,
                       breadcrumbs: CrashBreadcrumbStore? = nil) throws -> JSModuleEngine {
        let files = try moduleFiles(for: module)
        let mainJS = files.mainJS
        let manifestJSON = files.manifestJSON

        let bridge = bridge(sourceID: module.id, hosts: module.hosts)
        // 上下文池：≤6 个上下文 FIFO，同模块复用（QuickJSContextPool.shared）
        let runtime = try QuickJSContextPool.shared.acquire(moduleID: module.id) { id in
            QuickJSEngine(moduleID: id)
        }
        if let engine = runtime as? QuickJSEngine, let breadcrumbs {
            engine.setBreadcrumbHandler { step in
                breadcrumbs.record(step: step, detail: module.id)
            }
        }
        runtime.installBridge(bridge)
        try runtime.loadModule(mainJS: mainJS, manifestJSON: manifestJSON)
        // QuickJSRuntime 与 JSModuleEngine 为平行协议，此处实例必为 QuickJSEngine
        guard let engine = runtime as? JSModuleEngine else {
            throw SandboxError.scriptFailure("上下文池返回了非 QuickJS 引擎实例")
        }
        return engine
    }

    /// 卸载模块时同步销毁沙箱上下文
    public func destroyContext(moduleID: String) {
        QuickJSContextPool.shared.destroy(moduleID: moduleID)
    }
}
