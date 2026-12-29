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
                if isFongmiModule { siteCapsule }
                categoryTabs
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
                .background(Theme.darkBG)
            }
            .background(Theme.darkBG)
            .navigationTitle("")
            .navigationBarHidden(true)
        }
        .onAppear(perform: reload)
        .meriOnChange(of: model.activeModuleID) { _ in
            selectedSiteKey = nil
            fongmiCategories = []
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

    func reload() {
        guard let module = model.activeModule else { items = []; return }
        items = []
        if isFongmiModule {
            reloadFongmi(module)
            return
        }
        Task { @MainActor in
            do {
                // M2-1：QuickJS 沙箱真实执行模块 main.js
                let engine = try model.engineFactory.engine(for: module)
                let categories = try await engine.categories()
                let (list, _) = try await engine.catalogPage(
                    category: categories.first?.id ?? "", page: 1)
                items = list
                syncFollowRemarks(list)
                model.showToast("已加载 \(list.count) 条目（\(module.origin.label) · QuickJS）")
            } catch ModuleEngineFactory.EngineError.builtinModule, ModuleEngineFactory.EngineError.unsupported(_) {
                items = placeholderItems(module)
            } catch {
                // 沙箱异常 / 白名单拦截 / 网络失败：回退占位并如实提示
                items = placeholderItems(module)
                model.showToast("模块加载失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")")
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
    func reloadFongmi(_ module: SourceModule) {
        let enabled = (module.sites ?? []).filter { $0.enabled }
        guard let site = enabled.first(where: { $0.key == selectedSiteKey }) ?? enabled.first else {
            items = placeholderItems(module)
            return
        }
        if selectedSiteKey != site.key { selectedSiteKey = site.key }
        Task { @MainActor in
            do {
                let engine = try await model.engineFactory.fongmiEngine(for: module, siteKey: site.key)
                let categories = try await engine.categories()
                fongmiCategories = categories
                let category = categories.indices.contains(categoryIndex) ? categories[categoryIndex] : nil
                let (list, _) = try await engine.catalogPage(category: category?.id ?? "", page: 1)
                items = list
                syncFollowRemarks(list)
                model.showToast("已加载 \(list.count) 条（\(site.name)\(category.map { " · \($0.name)" } ?? "")）")
            } catch ModuleEngineFactory.EngineError.bridgeNotConfigured(_) {
                items = placeholderItems(module)
                model.showToast("「\(site.name)」为 JAR 站点：请在「我的 → 云桥」配置自部署服务")
            } catch {
                items = placeholderItems(module)
                model.showToast("站点加载失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")")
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

    var sourceCapsule: some View {
        HStack(spacing: 10) {
            Button {
                model.showSourceCenter = true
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.darkCard)
                .cornerRadius(20)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                model.showToast("搜索请使用「搜索」页")
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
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
                            .background(selectedSiteKey == site.key ? Theme.accent.opacity(0.25) : Theme.darkCard)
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
        isFongmiModule && !fongmiCategories.isEmpty
            ? fongmiCategories.map { $0.name }
            : staticCategories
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
                    .fill(Theme.darkCard)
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
