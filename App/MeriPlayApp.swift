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
    /// 启动安全模式：上次启动未走到稳定点（崩溃循环嫌疑）时为 true。
    /// 安全模式下不自动加载第三方模块、当前源回退 FongMi，
    /// 用户在站源中心重新启用（经隔离预检）后退出安全模式。
    @Published var safeMode = false
    @Published var safeModeNotice: String?
    /// 上次崩溃前最后一条面包屑（安全模式横幅显示崩溃位置）
    @Published var lastCrashBreadcrumb: CrashBreadcrumb?
    /// 启用/加载面包屑会话进行中（首页 reload 继续记录同一次会话）
    var breadcrumbSessionActive = false
    /// 正在隔离预检的模块 id（启用/切换时 UI 显示进度、禁用开关）
    @Published var preflightingModuleID: String?
    let launchSafety: LaunchSafety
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

        launchSafety = LaunchSafety(directory: storeDir)
        // 崩溃循环止血：启动最早期评估上次启动是否走到稳定点。
        // 标记同步落盘；若上次在启用/加载第三方模块时崩溃，
        // 本次进入安全模式并停用嫌疑模块，保证 App 能打开。
        let launchAssessment = launchSafety.beginLaunch()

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
        // 安全模式例外：上次崩溃时不恢复 GuoApp 当前源，停用嫌疑模块，
        // 回退到已启用的 FongMi 订阅（无则本地能力），先保证 App 能打开。
        if launchAssessment.crashedLastLaunch {
            safeMode = true
            lastCrashBreadcrumb = launchAssessment.lastBreadcrumb
            var suspectName: String?
            if let suspectID = launchAssessment.suspectModuleID,
               let suspect = sourceStore.module(id: suspectID) {
                suspectName = suspect.name
                sourceStore.setEnabled(false, moduleID: suspectID)
                engineFactory.destroyContext(moduleID: suspectID)
            }
            let fallback = sourceStore.all().first {
                $0.enabled && $0.available && $0.origin == .fongmi
            }
            activeModuleID = fallback?.id
            UserDefaults.standard.set(activeModuleID, forKey: "meriplay.activeModuleID")
            safeModeNotice = suspectName.map {
                "上次启动在加载「\($0)」时异常退出，已进入安全模式并停用该模块。可在站源中心重新启用（会先隔离预检）。"
            } ?? "上次启动异常退出，已进入安全模式：未自动加载第三方模块。可在站源中心重新启用。"
            if let crumb = launchAssessment.lastBreadcrumb {
                safeModeNotice = (safeModeNotice ?? "")
                    + "\n崩溃前最后一步：\(crumb.label)（\(crumb.step)）"
            }
        } else {
            let savedActiveID = UserDefaults.standard.string(forKey: "meriplay.activeModuleID")
            let enabledModules = sourceStore.all().filter { $0.enabled && $0.available && $0.origin != .local }
            let restored = enabledModules.first(where: { $0.id == savedActiveID })
            // 旧版本升级首启：旧版没有安全标记，若当前源是 GuoApp 模块，
            // 无法区分已崩溃循环与正常使用。先安全回退到 FongMi，
            // 保证第一次打开一定能进；重新启用经隔离预检后恢复。
            if launchAssessment.firstLaunchWithSafety,
               let restored, restored.origin == .guoapp {
                safeMode = true
                activeModuleID = enabledModules.first(where: { $0.origin == .fongmi })?.id
                UserDefaults.standard.set(activeModuleID, forKey: "meriplay.activeModuleID")
                safeModeNotice = "已进入安全模式：未自动加载「\(restored.name)」。在站源中心重新启用它（会先隔离预检）即可恢复。"
            } else {
                activeModuleID = restored?.id ?? enabledModules.first?.id
            }
        }
        // 首页稳定展示后清启动标记（5 秒无崩溃即视为稳定；
        // 模块试运行标记不受影响，见 LaunchSafety）。
        let safety = launchSafety
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            safety.markLaunchStable()
        }
    }

    /// 可复制的崩溃诊断信息（安全模式横幅「复制诊断信息」按钮）
    func crashDiagnosticText() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        var extra = [
            "MeriPlay \(version) (\(build))",
            "safeMode=\(safeMode) activeModule=\(activeModuleID ?? "nil")",
            "modules=" + sourceStore.all()
                .map { "\($0.id)/\($0.origin.rawValue)/enabled=\($0.enabled)" }
                .joined(separator: ","),
        ]
        if let notice = sourceStore.recoveryNotice {
            extra.append("storeRecovery=\(notice)")
        }
        return launchSafety.breadcrumbs.diagnosticText(extra: extra)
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

    /// 启用模块（站源中心开关）：GuoApp 脚本模块先隔离预检
    /// （后台独立引擎 loadModule + categories），成功才落盘启用并
    /// 设为当前源；预检失败保持停用并提示。试运行标记在预检前
    /// 同步落盘——预检期间若崩溃，下次启动安全模式能指出嫌疑模块，
    /// 且启用状态未落盘，不会形成崩溃循环。
    func enableModule(_ module: SourceModule) {
        guard module.available else { showToast("该源不可用"); return }
        guard module.origin == .guoapp, module.engine == .quickjsSandbox else {
            mutateStore { $0.setEnabled(true, moduleID: module.id) }
            showToast("\(module.name)：已启用")
            if module.origin == .fongmi { setActive(module) }
            return
        }
        guard preflightingModuleID == nil else { return }
        // 崩溃面包屑会话：从点击开关开始，每一步同步落盘。
        // 若本次启用瞬间闪退，下次启动横幅直接显示最后一步。
        breadcrumbSessionActive = true
        launchSafety.breadcrumbs.beginSession(
            step: "toggle.received", detail: "\(module.id) \(module.name)")
        preflightingModuleID = module.id
        launchSafety.beginModuleTrial(moduleID: module.id)
        launchSafety.breadcrumbs.record(step: "enable.preflight.start", detail: module.id)
        showToast("正在预检「\(module.name)」…")
        let factory = engineFactory
        let breadcrumbs = launchSafety.breadcrumbs
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await factory.preflight(module: module, breadcrumbs: breadcrumbs)
                await MainActor.run { [weak self] in
                    guard let strongSelf = self else { return }
                    strongSelf.launchSafety.endModuleTrial(moduleID: module.id)
                    strongSelf.preflightingModuleID = nil
                    strongSelf.safeMode = false
                    strongSelf.safeModeNotice = nil
                    strongSelf.lastCrashBreadcrumb = nil
                    breadcrumbs.record(step: "enable.persist.start", detail: module.id)
                    strongSelf.mutateStore { $0.setEnabled(true, moduleID: module.id) }
                    breadcrumbs.record(step: "enable.persist.done", detail: module.id)
                    breadcrumbs.record(step: "enable.switch.start", detail: module.id)
                    if let fresh = strongSelf.sourceStore.module(id: module.id) {
                        strongSelf.setActive(fresh)
                    }
                    breadcrumbs.record(step: "enable.switch.done", detail: module.id)
                    strongSelf.showToast("\(module.name)：预检通过，已启用")
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let strongSelf = self else { return }
                    breadcrumbs.record(step: "preflight.failed.handled", detail: module.id)
                    strongSelf.breadcrumbSessionActive = false
                    strongSelf.launchSafety.endModuleTrial(moduleID: module.id)
                    strongSelf.preflightingModuleID = nil
                    strongSelf.showToast("「\(module.name)」预检失败，未启用：\((error as? LocalizedError)?.errorDescription ?? "未知错误")")
                }
            }
        }
    }

    func disableModule(_ module: SourceModule) {
        mutateStore { $0.setEnabled(false, moduleID: module.id) }
        engineFactory.destroyContext(moduleID: module.id)
        showToast("\(module.name)：已停用")
    }

    /// 切换当前源（胶囊菜单/站源中心点行）：GuoApp 模块同样先预检，
    /// 避免切换瞬间在首页加载路径上崩溃且当前源已落盘。
    func requestActivate(_ module: SourceModule) {
        guard module.available else { showToast("该源不可用"); return }
        if module.origin == .guoapp, module.engine == .quickjsSandbox,
           module.id != activeModuleID {
            enableModule(module)
            return
        }
        setActive(module)
    }

    /// 安全模式兜底：停用全部第三方模块，当前源回退本地。
    func disableAllThirdPartyModules() {
        mutateStore { store in
            for module in store.all() where module.origin != .local {
                store.setEnabled(false, moduleID: module.id)
            }
        }
        for module in sourceStore.all() where module.origin != .local {
            engineFactory.destroyContext(moduleID: module.id)
        }
        activeModuleID = nil
        UserDefaults.standard.removeObject(forKey: "meriplay.activeModuleID")
        safeMode = false
        safeModeNotice = nil
        showToast("已停用全部第三方模块")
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
            // 稳定 ID：String.hashValue 每进程随机，旧写法导致同一订阅
            // 每次导入都是新模块、当前源恢复也对不上。改内容哈希。
            let stableID = "fongmi." + String(
                SHA256.hex(Data((name + "|" + (updateURL ?? "")).utf8)).prefix(16))
            let module = SourceModule(
                id: stableID,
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
