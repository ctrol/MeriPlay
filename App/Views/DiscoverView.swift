import SwiftUI
import MeriCore

/// 发现页（B-01~B-05）：源切换胶囊 + 分类 + 双列海报流。
/// M2-4：FongMi 订阅模块走站点级真实引擎（Vod-HTTP / JS 蜘蛛 / 云桥）。
struct DiscoverView: View {
    @EnvironmentObject var model: AppModel
    @State private var categoryIndex = 0
    @State private var items: [MediaItem] = []
    /// FongMi 订阅：站点选择与真实分类
    @State private var siteOptions: [FongMiSite] = []
    @State private var selectedSiteKey: String?
    @State private var fongmiCategories: [MediaCategory] = []
    /// 非 FongMi 模块（GuoApp 等）的真实分类
    @State private var moduleCategories: [MediaCategory] = []
    /// reload 代次：启用模块会同时触发 storeRevision 与 activeModuleID 两次 reload，
    /// 只认最新一代，避免双份引擎加载互相等锁、旧结果覆盖新结果。
    @State private var reloadGeneration = 0
    /// 正在执行的 reload 标识（模块+分类）：切换源会连触发多次 reload
    ///（activeModuleID/selectedSiteKey/categoryIndex/onAppear），同标识直接
    /// 合并，避免多份 catalogPage 在 JS 线程排队各跑一遍域名轮换。
    @State private var inFlightReloadKey: String?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var resumeTarget: ResumePlayTarget?

    struct ResumePlayTarget: Identifiable {
        let id = UUID()
        let source: MediaSource
        let historyID: String
        let resumeAt: Double
        let siteKey: String?
    }

    var staticCategories: [String] {
        ["推荐", "榜单", "电影", "剧集", "短剧", "动漫", "纪录片"]
    }

    var isFongmiModule: Bool {
        guard let module = model.activeModule else { return false }
        return module.origin == .fongmi && module.sites?.isEmpty == false
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                sourceCapsule
                if model.safeMode, let notice = model.safeModeNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .foregroundColor(.orange)
                        Text(notice)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("站源中心") { model.showSourceCenter = true }
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.cardBG)
                    .cornerRadius(10)
                    .padding(.horizontal, 14)
                }
                if isFongmiModule { siteCapsule }
                categoryTabs
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在加载\(model.activeModule.map { "「\($0.name)」" } ?? "")…域名轮换可能需要数十秒")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 8)
                }
                if let loadError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                        Text(loadError)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("重试") { reload(force: true) }
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.cardBG)
                    .cornerRadius(10)
                    .padding(.horizontal, 14)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 14) {
                        if let continued = model.playbackStore.continueWatching(limit: 1).first,
                           let source = mediaSource(from: continued) {
                            resumeCard(continued, source: source)
                        }
                        if let first = items.first {
                            featureCard(first)
                        }
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            // M3：详情页入口（线路/选集/云解析链起播）
                            NavigationLink {
                                if let module = model.activeModule {
                                    DetailView(module: module, siteKey: selectedSiteKey, item: item)
                                }
                            } label: {
                                posterCard(item, rank: index + 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }
                .background(Theme.pageBG)
            }
            .background(Theme.pageBG)
            .navigationTitle("")
            .navigationBarHidden(true)
        }
        .onAppear { reload() }
        .meriOnChange(of: model.activeModuleID) { _ in
            selectedSiteKey = nil
            fongmiCategories = []
            moduleCategories = []
            categoryIndex = 0
            reload()
        }
        .meriOnChange(of: model.storeRevision) { _ in reload() }
        .meriOnChange(of: model.historyRevision) { _ in }
        .meriOnChange(of: categoryIndex) { _ in reload() }
        .fullScreenCover(item: $resumeTarget) { target in
            NavigationView {
                PlayerScreen(
                    source: target.source,
                    historyID: target.historyID,
                    resumeAt: target.resumeAt,
                    siteKey: target.siteKey
                )
                .environmentObject(model)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { resumeTarget = nil }
                    }
                }
            }
        }
        .meriOnChange(of: selectedSiteKey) { _ in
            categoryIndex = 0
            reload()
        }
    }

    func reload(force: Bool = false) {
        guard let module = model.activeModule else { items = []; return }
        let key = "\(module.id)#\(categoryIndex)#\(selectedSiteKey ?? "")"
        if !force, inFlightReloadKey == key { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        inFlightReloadKey = key
        isLoading = true
        loadError = nil
        if isFongmiModule {
            reloadFongmi(module, generation: generation)
            return
        }
        // 安全模式下绝不自动加载 GuoApp 脚本模块（崩溃循环止血）；
        // 用户在站源中心重新启用并通过预检后才会退出安全模式。
        if model.safeMode, module.origin == .guoapp {
            inFlightReloadKey = nil
            isLoading = false
            items = []
            loadError = model.safeModeNotice ?? "安全模式：未自动加载第三方模块"
            return
        }
        items = []
        let factory = model.engineFactory
        let categoryIndex = self.categoryIndex
        // 试运行标记：加载 GuoApp 模块前同步落盘，崩溃后下次启动
        // 安全模式能指出并停用嫌疑模块；成功/已处理失败后清除。
        let safety = model.launchSafety
        if module.origin == .guoapp {
            safety.beginModuleTrial(moduleID: module.id)
            if model.breadcrumbSessionActive {
                safety.breadcrumbs.record(step: "home.reload.start", detail: module.id)
            }
        }
        // 引擎创建（含 loadModule）与模块执行都离开主线程（detached，
        // 不继承 MainActor）：真实模块 catalogPage 会多次 host.fetch
        // 域名轮换，堵主线程会被系统杀。
        let breadcrumbs = model.breadcrumbSessionActive ? safety.breadcrumbs : nil
        Task.detached(priority: .userInitiated) {
            do {
                breadcrumbs?.record(step: "home.engine.create.start", detail: module.id)
                let engine = try factory.engine(for: module, breadcrumbs: breadcrumbs)
                breadcrumbs?.record(step: "home.engine.create.done", detail: module.id)
                breadcrumbs?.record(step: "home.categories.start", detail: module.id)
                let categories = try await engine.categories()
                breadcrumbs?.record(step: "home.categories.done", detail: module.id)
                let category = categories.indices.contains(categoryIndex)
                    ? categories[categoryIndex] : categories.first
                breadcrumbs?.record(step: "home.catalog.start", detail: module.id)
                let (list, _) = try await engine.catalogPage(
                    category: category?.id ?? "", page: 1)
                breadcrumbs?.record(step: "home.catalog.done", detail: module.id)
                await MainActor.run {
                    if model.breadcrumbSessionActive {
                        safety.breadcrumbs.record(step: "enable.completed", detail: module.id)
                        model.breadcrumbSessionActive = false
                    }
                    safety.endModuleTrial(moduleID: module.id)
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    moduleCategories = categories
                    items = list
                    syncFollowRemarks(list)
                    model.showToast("已加载 \(list.count) 条目（\(module.name) · \(module.origin.label)）")
                }
            } catch ModuleEngineFactory.EngineError.builtinModule, ModuleEngineFactory.EngineError.unsupported(_) {
                await MainActor.run {
                    if model.breadcrumbSessionActive {
                        safety.breadcrumbs.record(step: "home.load.failed.handled", detail: module.id)
                        model.breadcrumbSessionActive = false
                    }
                    safety.endModuleTrial(moduleID: module.id)
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    items = placeholderItems(module)
                }
            } catch {
                await MainActor.run {
                    if model.breadcrumbSessionActive {
                        safety.breadcrumbs.record(step: "home.load.failed.handled", detail: module.id)
                        model.breadcrumbSessionActive = false
                    }
                    safety.endModuleTrial(moduleID: module.id)
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    items = []
                    loadError = "「\(module.name)」加载失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")"
                }
            }
        }
    }

    /// 列表刷新时同步追剧角标（M4-3）：仅已追剧且 remark 变化时落盘，驱动「追剧 › 有更新」
    func syncFollowRemarks(_ list: [MediaItem]) {
        for item in list where model.playbackStore.isFollowed(id: item.id) {
            model.playbackStore.updateRemark(id: item.id, remark: item.remark)
        }
    }

    /// FongMi 订阅：按站点分流引擎（M2-4/M2-5）
    func reloadFongmi(_ module: SourceModule, generation: Int) {
        let enabled = (module.sites ?? []).filter { $0.enabled }
        guard let site = enabled.first(where: { $0.key == selectedSiteKey }) ?? enabled.first else {
            inFlightReloadKey = nil
            isLoading = false
            items = placeholderItems(module)
            return
        }
        if selectedSiteKey != site.key { selectedSiteKey = site.key }
        let factory = model.engineFactory
        let categoryIndex = self.categoryIndex
        Task.detached(priority: .userInitiated) {
            do {
                let engine = try await factory.fongmiEngine(for: module, siteKey: site.key)
                let categories = try await engine.categories()
                let category = categories.indices.contains(categoryIndex) ? categories[categoryIndex] : nil
                let (list, _) = try await engine.catalogPage(category: category?.id ?? "", page: 1)
                await MainActor.run {
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    fongmiCategories = categories
                    items = list
                    syncFollowRemarks(list)
                    model.showToast("已加载 \(list.count) 条（\(site.name)\(category.map { " · \($0.name)" } ?? "")）")
                }
            } catch ModuleEngineFactory.EngineError.bridgeNotConfigured(_) {
                await MainActor.run {
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    items = placeholderItems(module)
                    model.showToast("「\(site.name)」为 JAR 站点：请在「我的 → 云桥」配置自部署服务")
                }
            } catch {
                await MainActor.run {
                    guard generation == reloadGeneration else { return }
                    inFlightReloadKey = nil
                    isLoading = false
                    items = []
                    loadError = "「\(site.name)」加载失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")"
                }
            }
        }
    }

    func placeholderItems(_ module: SourceModule) -> [MediaItem] {
        (1...8).map { index in
            MediaItem(
                sourceId: module.id,
                originId: "demo-\(index)",
                title: "占位条目 \(index)",
                remark: module.origin == .bt ? "BT 模块" : "更新至 \(index) 集"
            )
        }
    }

    /// 已启用的点播源（FongMi 订阅 + GuoApp 模块）：首页可直接切换，
    /// 不必进站源中心。BT/本地能力不产出点播列表，不在此列。
    var switchableModules: [SourceModule] {
        model.sourceStore.all().filter {
            $0.enabled && $0.available && ($0.origin == .fongmi || $0.origin == .guoapp)
        }
    }

    var sourceCapsule: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(switchableModules) { module in
                    Button {
                        model.requestActivate(module)
                    } label: {
                        Label(
                            "\(module.name) · \(module.origin.label)",
                            systemImage: module.id == model.activeModuleID ? "checkmark" : "circle"
                        )
                    }
                }
                if switchableModules.isEmpty {
                    Text("暂无已启用的站源")
                }
                Divider()
                Button {
                    model.showSourceCenter = true
                } label: {
                    Label("站源中心（导入 / 启停）", systemImage: "shippingbox")
                }
            } label: {
                HStack(spacing: 6) {
                    Text(model.activeModule?.name ?? "选择站源")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if let module = model.activeModule {
                        OriginBadge(origin: module.origin, compact: true)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.cardBG)
                .cornerRadius(20)
            }

            Spacer()

            Button {
                model.showToast("搜索请使用「搜索」页")
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundColor(.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    /// FongMi 站点胶囊（仅订阅模块显示）
    var siteCapsule: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(siteOptions, id: \.key) { site in
                    Button {
                        selectedSiteKey = site.key
                    } label: {
                        Text(site.name)
                            .font(.system(size: 12, weight: selectedSiteKey == site.key ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(selectedSiteKey == site.key ? Theme.accent.opacity(0.25) : Theme.cardBG)
                            .foregroundColor(selectedSiteKey == site.key ? Theme.accent : .secondary)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 2)
        .onAppear {
            siteOptions = (model.activeModule?.sites ?? []).filter { $0.enabled }
        }
    }

    var categoryTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(displayCategories.enumerated()), id: \.offset) { index, name in
                    Button {
                        categoryIndex = index
                    } label: {
                        Text(name)
                            .font(.system(size: 13, weight: categoryIndex == index ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(categoryIndex == index ? Theme.accent.opacity(0.2) : Color.clear)
                            .foregroundColor(categoryIndex == index ? Theme.accent : .secondary)
                            .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 6)
    }

    var displayCategories: [String] {
        if isFongmiModule, !fongmiCategories.isEmpty {
            return fongmiCategories.map { $0.name }
        }
        if !moduleCategories.isEmpty {
            return moduleCategories.map { $0.name }
        }
        return staticCategories
    }

    /// 真实「继续观看」卡（M4-1）：点击恢复断点起播
    func resumeCard(_ entry: WatchHistoryEntry, source: MediaSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 14)
                .fill(LinearGradient(colors: [Theme.brandGreen.opacity(0.35), Theme.brandYellow.opacity(0.25)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 120)
                .overlay(
                    VStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 34))
                            .foregroundColor(.white)
                        Text("继续观看 · \(Int(entry.progress * 100))%")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                )
            Text(entry.episodeName.map { "\(entry.title) · \($0)" } ?? entry.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            ProgressView(value: entry.progress)
                .tint(Theme.accent)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            resumeTarget = ResumePlayTarget(
                source: source, historyID: entry.id,
                resumeAt: entry.position, siteKey: entry.siteKey)
        }
    }

    /// 首推大卡：点击进入详情选集
    func featureCard(_ item: MediaItem) -> some View {
        NavigationLink {
            if let module = model.activeModule {
                DetailView(module: module, siteKey: selectedSiteKey, item: item)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.brandYellow.opacity(0.25)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 120)
                    .overlay(
                        VStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 30))
                                .foregroundColor(.white)
                            Text("精选推荐")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                        }
                    )
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    func posterCard(_ item: MediaItem, rank: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.cardBG)
                    .frame(height: 170)
                    .overlay(
                        Image(systemName: "film")
                            .font(.system(size: 30))
                            .foregroundColor(.secondary.opacity(0.5))
                    )
                    .blur(radius: model.settings.coverBlur ? 8 : 0)
                if rank <= 3 {
                    Text("\(rank)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.accent)
                        .cornerRadius(8)
                        .padding(6)
                }
            }
            Text(item.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            if let remark = item.remark {
                Text(remark)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }
}
