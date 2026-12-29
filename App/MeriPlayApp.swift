import SwiftUI
import MeriCore

/// App 级状态容器：桥接 MeriCore 的 Store/Installer/Network 到 SwiftUI。
@MainActor
final class AppModel: ObservableObject {
    let files: JSONFileStore
    let installer: ManifestInstaller
    let network: WhitelistNetworkClient
    let settingsStore: JSONFileStore
    let sourceStore: SourceStore
    /// 模块执行引擎工厂（M2-1：QuickJS-NG 沙箱真实接入）
    let engineFactory: ModuleEngineFactory
    /// BT 引擎（M2-3：libtorrent 真实接入；初始化失败降级 Stub 并如实提示）
    let btEngine: TorrentEngine
    /// 本地流服务（127.0.0.1 byte-range 边下边播）
    let streamServer: POSIXStreamServer?
    @Published var btEngineDegraded = false
    /// libtorrent 初始化失败的具体原因（诊断台展示，避免 try? 静默吞错）
    @Published var btEngineInitError: String?

    /// 观看历史 / 继续观看 / 追剧（M4-1、M4-3）
    let playbackStore: PlaybackStore
    /// 离线导出管理器（M4-4）
    let downloadManager: MediaExportManager

    @Published var settings: AppSettings {
        didSet {
            settingsStore.save(settings, to: "settings.json")
            // 云桥配置（M2-5）：写入即同步工厂，JAR 站点即时可用
            engineFactory.cloudBridgeConfig = settings.cloudBridge
            network.update(policy: WhitelistNetworkClient.Policy(
                strictWhitelist: settings.strictWhitelist,
                extraHeaders: [:]
            ))
        }
    }
    @Published var termsAccepted: Bool
    /// 站源中心 Sheet
    @Published var showSourceCenter = false
    /// GuoApp zip 文档选择器回调（由 UIKit UIDocumentPicker 回传可读副本）
    @Published var pickedZipURL: URL?
    /// 当前激活源（发现页顶部胶囊）
    @Published var activeModuleID: String?
    @Published var toast: String?
    /// SourceStore 非观察对象，通过该令牌驱动界面刷新
    @Published var storeRevision = 0
    /// PlaybackStore 非观察对象，通过该令牌驱动历史/继续观看刷新
    @Published var historyRevision = 0

    func mutateStore(_ block: (SourceStore) -> Void) {
        block(sourceStore)
        // 当前源被停用/删除时自动切到下一个已启用源，避免首页停留在已停用源
        if let id = activeModuleID {
            let current = sourceStore.module(id: id)
            if current == nil || current?.enabled == false || current?.available == false {
                activeModuleID = sourceStore.all()
                    .first(where: { $0.enabled && $0.available && $0.origin != .local })?.id
                UserDefaults.standard.set(activeModuleID, forKey: "meriplay.activeModuleID")
            }
        }
        storeRevision += 1
    }

    func notifyHistoryChanged() { historyRevision += 1 }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storeDir = docs.appendingPathComponent("store", isDirectory: true)
        let moduleDir = docs.appendingPathComponent("modules", isDirectory: true)
        files = JSONFileStore(directory: storeDir)
        settingsStore = files
        installer = ManifestInstaller(modulesRoot: moduleDir)
        network = WhitelistNetworkClient()
        sourceStore = SourceStore(store: JSONFileStore(directory: storeDir))
        playbackStore = PlaybackStore(store: JSONFileStore(directory: storeDir))
        downloadManager = MediaExportManager(store: JSONFileStore(directory: storeDir))
        engineFactory = ModuleEngineFactory(
            network: network,
            modulesRoot: moduleDir,
            bridgeRoot: storeDir.appendingPathComponent("bridges", isDirectory: true)
        )

        // BT 引擎（M2-3）：libtorrent session + 127.0.0.1 流服务
        let server = POSIXStreamServer()
        do {
            btEngine = try LibtorrentEngine(
                savePath: docs.appendingPathComponent("downloads", isDirectory: true),
                streamServer: server
            )
            streamServer = server
            btEngineInitError = nil
        } catch {
            btEngine = StubTorrentEngine()
            streamServer = nil
            btEngineDegraded = true
            btEngineInitError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }

        // 注意：Swift 要求所有无默认值的存储属性初始化完毕后，才可访问 self 的其他属性；
        // 先用局部变量加载，再一次性完成 settings / termsAccepted 初始化。
        let initialSettings = files.load(AppSettings.self, from: "settings.json") ?? AppSettings()
        settings = initialSettings
        termsAccepted = UserDefaults.standard.bool(forKey: "meriplay.terms.v1")
        // M2-5：云桥配置注入引擎工厂（JAR 站点经用户自建云桥消费）
        engineFactory.cloudBridgeConfig = initialSettings.cloudBridge
        // 持久化的严格白名单策略在启动时即刻生效
        network.update(policy: WhitelistNetworkClient.Policy(
            strictWhitelist: initialSettings.strictWhitelist,
            extraHeaders: [:]
        ))

        // 当前源持久化恢复：启用 GuoApp 后闪退/重启不应又跳回第一个 FongMi 订阅，
        // 否则用户会以为已启用的模块在前端不存在。失效时回退第一个已启用源。
        let savedActiveID = UserDefaults.standard.string(forKey: "meriplay.activeModuleID")
        let enabledModules = sourceStore.all().filter { $0.enabled && $0.available && $0.origin != .local }
        activeModuleID = enabledModules.first(where: { $0.id == savedActiveID })?.id
            ?? enabledModules.first?.id
    }

    func acceptTerms() {
        termsAccepted = true
        UserDefaults.standard.set(true, forKey: "meriplay.terms.v1")
    }

    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }

    // MARK: - 设置联动

    func applyNetworkPolicy() {
        network.update(policy: WhitelistNetworkClient.Policy(
            strictWhitelist: settings.strictWhitelist,
            extraHeaders: [:]
        ))
    }

    var activeModule: SourceModule? {
        guard let id = activeModuleID else { return nil }
        return sourceStore.module(id: id)
    }

    func setActive(_ module: SourceModule) {
        guard module.available else {
            showToast("该源不可用")
            return
        }
        activeModuleID = module.id
        UserDefaults.standard.set(module.id, forKey: "meriplay.activeModuleID")
        showSourceCenter = false
        showToast("已切换：\(module.name)")
    }

    // MARK: - 导入（含 adult 二次确认与导入审核）

    @discardableResult
    func importGuoApp(manifestData: Data, mainJS: Data?, updateURL: String? = nil) -> Result<SourceModule, Error> {
        do {
            if settings.importReview && manifestData.isEmpty {
                return .failure(ImportError.emptyImport)
            }
            var module = try installer.installGuoApp(manifestData: manifestData, mainJS: mainJS)
            if let updateURL { module.updateURL = updateURL }
            if module.adult && !settings.adultAllowed {
                mutateStore { $0.upsert(module) }
                return .success(module)  // 导入成功但保持禁用，提示需二次确认
            }
            mutateStore { $0.upsert(module) }
            return .success(module)
        } catch {
            return .failure(error)
        }
    }

    func importFongMi(text: String, name: String, updateURL: String? = nil) -> Result<SourceModule, Error> {
        do {
            let config = try FongMiConfigParser.parse(text)
            let unavailable = config.sites.filter { !$0.enabled }.count
            let jsCount = config.sites.filter { $0.engine == .jsSpider }.count
            let jarCount = config.sites.filter { $0.engine == .needCloudBridge }.count
            // 域名白名单：站点 api host + parses 域名 + 直播订阅/EPG 域名（M3-1 / M4-2）
            let siteHosts = config.sites.compactMap { URL(string: $0.api)?.host }
            let parseHosts = config.parses.compactMap { URL(string: $0.url)?.host }
            let liveHosts = config.liveSources.flatMap { $0.urls.compactMap(\.host) }
                + config.liveSources.compactMap { $0.epgURL?.host }
            let liveCount = config.liveSources.count + config.liveGroups.count
            let module = SourceModule(
                id: "fongmi.\(abs(name.hashValue))",
                name: name,
                version: "1.0",
                origin: .fongmi, kind: .vod,
                hosts: Array(Set(siteHosts + parseHosts + liveHosts).filter { !$0.isEmpty }),
                enabled: false, available: true,
                compatibilityBadge: "\(config.sites.count) 站 · \(jsCount) JS · \(jarCount) 需云桥"
                    + (config.parses.isEmpty ? " · 无 parses" : " · \(config.parses.count) 解析")
                    + (liveCount == 0 ? "" : " · \(liveCount) 直播"),
                engine: .nativeDeclared,
                sites: config.sites,
                parses: config.parses,
                liveGroups: config.liveGroups.isEmpty ? nil : config.liveGroups,
                liveSources: config.liveSources.isEmpty ? nil : config.liveSources,
                updateURL: updateURL
            )
            mutateStore { $0.upsert(module) }
            _ = unavailable
            return .success(module)
        } catch {
            return .failure(error)
        }
    }

    func importBT(manifestData: Data, mainJS: Data? = nil, updateURL: String? = nil) -> Result<SourceModule, Error> {
        do {
            var module = try installer.installBT(manifestData: manifestData, mainJS: mainJS)
            if let updateURL { module.updateURL = updateURL }
            mutateStore { $0.upsert(module) }
            return .success(module)
        } catch {
            return .failure(error)
        }
    }
}

enum ImportError: LocalizedError {
    case emptyImport
    var errorDescription: String? {
        switch self {
        case .emptyImport: return "导入内容为空"
        }
    }
}
