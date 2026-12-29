import SwiftUI
import MeriCore

/// 详情页（B-04）：线路 / 选集 → resolveMedia → 云解析链分流（M3-1，P-09）。
/// - 直链源：直接播放
/// - needsParse=1 且订阅含 parses：ParseChainEngine 按序解析（JSON 直链 / 嗅探计划）
/// - 嗅探计划：SniffWebView（App 层 WKWebView JS 注入）截获真实媒体地址后起播
struct DetailView: View {
    @EnvironmentObject var model: AppModel
    let module: SourceModule
    let siteKey: String?
    let item: MediaItem

    @State private var detail: MediaDetail?
    @State private var loading = false
    @State private var errorText: String?
    @State private var selectedLine: String?
    @State private var resolvingEpisode: String?
    @State private var playTarget: PlayTarget?
    @State private var sniffPlan: ParseChainEngine.SniffPlan?
    @State private var lastEpisode: Episode?

    struct PlayTarget: Identifiable {
        let id = UUID()
        let source: MediaSource
        let historyID: String
        let historyTitle: String
        let siteKey: String?
        let resumeAt: Double?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(Theme.pageBG)
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .onAppear(perform: loadDetail)
        .fullScreenCover(item: $playTarget) { target in
            NavigationView {
                PlayerScreen(
                    source: target.source,
                    historyID: target.historyID,
                    historyTitle: target.historyTitle,
                    resumeAt: target.resumeAt,
                    siteKey: target.siteKey
                )
                .environmentObject(model)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { playTarget = nil }
                        }
                    }
            }
        }
        .sheet(item: $sniffPlan) { plan in
            SniffFlowView(plan: plan) { source in
                sniffPlan = nil
                if let episode = lastEpisode {
                    playTarget = makePlayTarget(source: source, episode: episode)
                } else {
                    let key = WatchHistoryEntry.makeID(sourceId: item.sourceId, originId: item.originId)
                    playTarget = PlayTarget(source: source, historyID: key,
                                            historyTitle: item.title, siteKey: siteKey,
                                            resumeAt: model.playbackStore.entry(id: key)?.position)
                }
            } onCancel: {
                sniffPlan = nil
            }
        }
    }

    // MARK: 详情加载

    func loadDetail() {
        loading = true
        errorText = nil
        Task { @MainActor in
            defer { loading = false }
            do {
                let engine: JSModuleEngine
                if module.origin == .fongmi {
                    engine = try await model.engineFactory.fongmiEngine(for: module, siteKey: siteKey)
                } else {
                    // 引擎创建含 loadModule，离开主线程，避免与执行中的模块调用等锁冻屏
                    let factory = model.engineFactory
                    engine = try await Task.detached { try factory.engine(for: module) }.value
                }
                var result = try await engine.detail(id: item.originId)
                result.isFollowed = model.playbackStore.isFollowed(id: result.item.id)
                model.playbackStore.markRemarkSeen(id: result.item.id, remark: result.item.remark ?? item.remark)
                detail = result
                selectedLine = result.lines.keys.sorted().first
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "详情加载失败"
            }
        }
    }

    func toggleFollow(id: String) {
        guard !model.settings.incognito else {
            model.showToast("无痕模式不保存追剧")
            return
        }
        let entry = FollowEntry(
            id: id, sourceId: item.sourceId, originId: item.originId,
            title: item.title, coverURL: item.cover,
            remark: detail?.item.remark ?? item.remark,
            lastSeenRemark: detail?.item.remark ?? item.remark,
            siteKey: siteKey
        )
        let active = model.playbackStore.toggleFollow(entry)
        detail?.isFollowed = active
        model.notifyHistoryChanged()
        model.showToast(active ? "已加入追剧" : "已取消追剧")
    }

    // MARK: 选集播放（含云解析链）

    func play(_ episode: Episode) {
        guard resolvingEpisode == nil else { return }
        resolvingEpisode = episode.id
        lastEpisode = episode
        Task { @MainActor in
            defer { resolvingEpisode = nil }
            do {
                let engine: JSModuleEngine
                if module.origin == .fongmi {
                    engine = try await model.engineFactory.fongmiEngine(for: module, siteKey: siteKey)
                } else {
                    // 引擎创建含 loadModule，离开主线程，避免与执行中的模块调用等锁冻屏
                    let factory = model.engineFactory
                    engine = try await Task.detached { try factory.engine(for: module) }.value
                }
                let source = try await engine.resolveMedia(episodeID: episode.raw)

                // P-09 解析链：needsParse=1 → parses 顺序解析
                if source.needsParse {
                    guard let chain = model.engineFactory.parseChain(for: module) else {
                        model.showToast("该集需云解析，但订阅未提供 parses 规则")
                        return
                    }
                    let outcome = try await chain.resolve(
                        pageURL: source.url.absoluteString,
                        pageHeaders: source.headers)
                    switch outcome {
                    case .direct(let resolved):
                        model.showToast("云解析成功：\(resolved.parserName ?? "")")
                        playTarget = makePlayTarget(source: resolved, episode: episode)
                    case .needsSniff(let plan):
                        model.showToast("「\(plan.parseName)」为嗅探解析，已打开解析页")
                        sniffPlan = plan
                    }
                } else {
                    playTarget = makePlayTarget(source: source, episode: episode)
                }
            } catch ParseChainEngine.ParseChainError.allFailed(let reasons) {
                model.showToast("解析链失败：\(reasons.joined(separator: "；"))")
            } catch {
                model.showToast((error as? LocalizedError)?.errorDescription ?? "起播失败")
            }
        }
    }

    /// 统一构造续播目标（M4-1）：嗅探成功后也复用同一历史键
    func makePlayTarget(source: MediaSource, episode: Episode) -> PlayTarget {
        let key = WatchHistoryEntry.makeID(
            sourceId: item.sourceId, originId: item.originId,
            lineName: episode.lineName, episodeName: episode.name)
        let saved = model.playbackStore.entry(id: key)
        return PlayTarget(
            source: source,
            historyID: key,
            historyTitle: item.title,
            siteKey: siteKey,
            resumeAt: saved?.position
        )
    }

    // MARK: 视图

    var header: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Theme.cardBG)
                .frame(width: 96, height: 136)
                .overlay(
                    Image(systemName: "film")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary.opacity(0.5))
                )
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                if let remark = item.remark {
                    Text(remark).font(.system(size: 12)).foregroundColor(Theme.accent)
                }
                HStack(spacing: 8) {
                    if let year = item.year { Text(year).font(.system(size: 12)).foregroundColor(.secondary) }
                    if let area = item.area { Text(area).font(.system(size: 12)).foregroundColor(.secondary) }
                    Text(module.origin.label).font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.color(for: module.origin).opacity(0.2))
                        .cornerRadius(6)
                }
                if let desc = detail?.description, !desc.isEmpty {
                    Text(desc).font(.system(size: 12)).foregroundColor(.secondary)
                        .lineLimit(4)
                }
                let followID = unifiedID(sourceId: item.sourceId, originId: item.originId)
                let followed = model.playbackStore.isFollowed(id: followID)
                Button {
                    toggleFollow(id: followID)
                } label: {
                    Label(followed ? "已追剧" : "追剧", systemImage: followed ? "heart.fill" : "heart")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(followed ? Theme.accent : .secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    @ViewBuilder
    var content: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView()
                Text("加载详情…").font(.system(size: 12)).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorText {
            VStack(spacing: 10) {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13)).foregroundColor(.red)
                Button("重试") { loadDetail() }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            episodeList(detail)
        }
    }

    func episodeList(_ detail: MediaDetail) -> some View {
        let lineNames = detail.lines.keys.sorted()
        return List {
            if lineNames.count > 1 {
                Section("线路") {
                    Picker("", selection: $selectedLine) {
                        ForEach(lineNames, id: \.self) { Text($0).tag($0 as String?) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            Section(selectedLine ?? "选集") {
                let episodes = detail.lines[selectedLine ?? ""] ?? []
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                    ForEach(episodes) { episode in
                        Button {
                            play(episode)
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Theme.cardBG)
                                if resolvingEpisode == episode.id {
                                    ProgressView()
                                } else {
                                    Text(episode.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(Theme.accent)
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                }
                            }
                            .frame(height: 36)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            if detail.lines.isEmpty {
                Text("该源未返回选集（vod_play_url 为空）")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
    }
}
