import SwiftUI
import UIKit
import MeriCore

/// 记录页（U-02 + §2.8 任务面板）：观看记录 / 下载 / BT 任务三段。
/// M2-3：BT 任务接真实 libtorrent 引擎，支持磁力解析、状态轮询与边下边播起播。
struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var segment = 0
    @State private var tasks: [TorrentTask] = []
    @State private var magnetInput = ""
    @State private var showMagnetSheet = false
    @State private var playing: StreamTarget?
    @State private var playingHistory: HistoryPlayTarget?
    @State private var showAddDownload = false
    @State private var downloadURL = ""
    @State private var downloadTitle = ""
    @State private var shareURL: ShareURL?
    @State private var refreshTimer: Timer?
    @State private var dhtNodes = 0
    @State private var trackerTaskID: String?
    @State private var trackerInput = ""

    struct StreamTarget: Identifiable {
        let id = UUID()
        let url: URL
        let title: String
    }

    struct HistoryPlayTarget: Identifiable {
        let id = UUID()
        let source: MediaSource
        let historyID: String
        let resumeAt: Double?
        let siteKey: String?
    }

    var segments: [String] { ["观看记录", "下载", "BT 任务"] }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { index, name in
                        Text(name).tag(index)
                    }
                }
                .pickerStyle(.segmented)
                .padding(14)

                switch segment {
                case 0: watchHistory
                case 1: downloads
                default: btTasks
                }
            }
            .navigationTitle("记录")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showMagnetSheet) {
                magnetSheet
                    .environmentObject(model)
            }
            .sheet(isPresented: $showAddDownload) {
                addDownloadSheet
                    .environmentObject(model)
            }
            .sheet(item: $shareURL) { target in
                ShareSheet(items: [target.url])
            }
            .fullScreenCover(item: $playing) { target in
                NavigationView {
                    PlayerScreen(source: MediaSource(
                        url: target.url,
                        format: .mp4,
                        title: target.title
                    ))
                    .environmentObject(model)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { playing = nil }
                        }
                    }
                }
            }
            .fullScreenCover(item: $playingHistory) { target in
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
                            Button("关闭") { playingHistory = nil }
                        }
                    }
                }
            }
            .onAppear(perform: startRefresh)
            .onDisappear { refreshTimer?.invalidate(); refreshTimer = nil }
        }
    }

    /// 状态轮询（引擎内部 alert 线程维护快照，UI 2s 拉取）
    func startRefresh() {
        refreshTaskList()
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            // Timer 在主 runloop 触发，assumeIsolated 满足 MainActor 隔离检查
            MainActor.assumeIsolated { refreshTaskList() }
        }
    }

    func refreshTaskList() {
        tasks = model.btEngine.allTasks()
        dhtNodes = (model.btEngine as? LibtorrentEngine)?.dhtNodeCount() ?? 0
    }

    // MARK: - 观看记录（U-02）

    var historyGroups: [(String, [WatchHistoryEntry])] {
        let all = model.playbackStore.allHistory()
        let cal = Calendar.current
        let today = all.filter { cal.isDateInToday($0.updatedAt) }
        let yesterday = all.filter { cal.isDateInYesterday($0.updatedAt) }
        let older = all.filter { !cal.isDateInToday($0.updatedAt) && !cal.isDateInYesterday($0.updatedAt) }
        return [
            ("今天", today), ("昨天", yesterday), ("更早", older)
        ].filter { !$0.1.isEmpty }
    }

    var watchHistory: some View {
        List {
            if let continued = model.playbackStore.continueWatching(limit: 1).first,
               let source = mediaSource(from: continued) {
                Section("继续观看") {
                    Button {
                        playingHistory = HistoryPlayTarget(
                            source: source, historyID: continued.id,
                            resumeAt: continued.position, siteKey: continued.siteKey)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(continued.title).font(.system(size: 14, weight: .semibold))
                                Spacer()
                                Text(formatTime(continued.position)).font(.system(size: 11)).foregroundColor(.secondary)
                            }
                            Text(continued.episodeName ?? "续播上次进度")
                                .font(.system(size: 12)).foregroundColor(.secondary)
                            ProgressView(value: continued.progress)
                                .tint(Theme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if model.settings.incognito {
                Section {
                    Label("无痕模式已开启：本会话不写入历史与进度", systemImage: "eye.slash")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.accent)
                }
            }
            if model.playbackStore.allHistory().isEmpty {
                Section {
                    Text("暂无观看记录。播放任意影片后将自动记录断点，可从「继续观看」一键续播。")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            ForEach(historyGroups, id: \.0) { sectionTitle, entries in
                Section(sectionTitle) {
                    ForEach(entries) { entry in
                        HStack(spacing: 10) {
                            Button {
                                playHistory(entry)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        if let ep = entry.episodeName {
                                            Text(ep).font(.system(size: 11)).foregroundColor(.secondary)
                                        }
                                        if entry.duration > 0 {
                                            Text("\(formatTime(entry.position)) / \(formatTime(entry.duration))")
                                                .font(.system(size: 11)).foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text("\(Int(entry.progress * 100))%")
                                            .font(.system(size: 11)).foregroundColor(Theme.accent)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            Button {
                                model.playbackStore.removeHistory(id: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle").font(.system(size: 13)).foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if !model.playbackStore.allHistory().isEmpty {
                Section {
                    Button {
                        model.playbackStore.clearHistory()
                        model.showToast("观看记录已清空")
                    } label: {
                        Text("清空观看记录").font(.system(size: 14)).foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    func playHistory(_ entry: WatchHistoryEntry) {
        guard let source = mediaSource(from: entry) else {
            model.showToast("该记录缺少起播地址，请从站源重新进入")
            return
        }
        playingHistory = HistoryPlayTarget(
            source: source, historyID: entry.id,
            resumeAt: entry.position, siteKey: entry.siteKey)
    }

    func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var downloads: some View {
        List {
            Section {
                Button {
                    showAddDownload = true
                } label: {
                    Label("添加离线导出（HLS / MP4 → MP4）", systemImage: "arrow.down.to.line")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.accent)
                }
                .buttonStyle(.plain)
                Text("仅限合法授权内容：导出文件保存在沙箱缓存，完成后点「分享」转存到「文件」App。加密或 DRM 内容不支持系统导出。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Section("任务（\(model.downloadManager.items.count)）") {
                if model.downloadManager.items.isEmpty {
                    Text("暂无下载任务")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                ForEach(model.downloadManager.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text(downloadStateLabel(item.state))
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        if item.state == .exporting || item.state == .waiting {
                            ProgressView(value: item.progress, total: 1)
                                .tint(Theme.accent)
                            Text("\(Int(item.progress * 100))%")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        if let error = item.errorText {
                            Text(error).font(.system(size: 11)).foregroundColor(.orange)
                        }
                        HStack(spacing: 16) {
                            if item.state == .completed, let url = item.destinationURL {
                                Button {
                                    shareURL = ShareURL(url: url)
                                } label: {
                                    Label("分享 / 存储到文件", systemImage: "square.and.arrow.up")
                                        .font(.system(size: 12)).foregroundColor(Theme.accent)
                                }
                                .buttonStyle(.plain)
                                Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .binary))
                                    .font(.system(size: 11)).foregroundColor(.secondary)
                            }
                            if item.state == .exporting {
                                Button {
                                    model.downloadManager.cancel(item)
                                } label: {
                                    Label("取消", systemImage: "xmark.circle")
                                        .font(.system(size: 12)).foregroundColor(.orange)
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                            Button {
                                model.downloadManager.remove(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                                    .font(.system(size: 12)).foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if model.downloadManager.items.contains(where: { $0.state == .completed }) {
                Section {
                    Button {
                        model.downloadManager.clearCompleted()
                    } label: {
                        Text("清理已完成导出").font(.system(size: 13)).foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    func downloadStateLabel(_ state: DownloadState) -> String {
        switch state {
        case .waiting: return "等待中"
        case .exporting: return "导出中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    var addDownloadSheet: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 14) {
                Text("粘贴直链（HLS .m3u8 或 MP4）")
                    .font(.system(size: 14, weight: .semibold))
                TextField("https://…/video.m3u8", text: $downloadURL)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("文件名（可选）", text: $downloadTitle)
                    .textFieldStyle(.roundedBorder)
                Text("导出经系统 AVAssetExportSession 合并转封装为 MP4；仅用于合法授权内容，App 不缓存第三方站点凭据。")
                    .font(.system(size: 11)).foregroundColor(.secondary)
                Button {
                    startDownload()
                } label: {
                    Text("开始导出")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.accent)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)
                .disabled(downloadURL.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
            }
            .padding(16)
            .navigationTitle("新建离线导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showAddDownload = false }
                }
            }
        }
    }

    func startDownload() {
        let text = downloadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme == "http" || url.scheme == "https" else {
            model.showToast("请输入合法的 http(s) 直链")
            return
        }
        model.downloadManager.add(url: url, title: downloadTitle)
        showAddDownload = false
        downloadURL = ""
        downloadTitle = ""
        model.showToast("已开始离线导出")
    }

    // MARK: - BT 任务（T-01/T-03）

    var btTasks: some View {
        List {
            Section {
                Button {
                    showMagnetSheet = true
                } label: {
                    Label("粘贴磁力链接", systemImage: "doc.on.clipboard")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.accent)
                }
                // M3-2：磁力搜索入口在「搜索 › BT 模块」范围（BtRuleParser v1 声明式规则）
                Button {
                    showMagnetSheet = false
                    model.showToast("磁力搜索请使用「搜索 › BT 模块」范围")
                } label: {
                    Label("磁力搜索（搜索 › BT 模块）", systemImage: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.color(for: .bt))
                }
            }
            Section("进行中 / 已完成") {
                if tasks.isEmpty {
                    Text("暂无 BT 任务。App 不内置任何公开磁力站或 Tracker，请使用本地合法种子或自有 BT 模块。")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                ForEach(tasks) { task in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(task.name)
                                .font(.system(size: 14, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(stateLabel(task))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: task.progress, total: 1)
                            .tint(Theme.color(for: .bt))
                        HStack(spacing: 12) {
                            Text("↓ \(ByteCountFormatter.string(fromByteCount: task.downloadRate, countStyle: .binary))/s")
                            Text("↑ \(ByteCountFormatter.string(fromByteCount: task.uploadRate, countStyle: .binary))/s")
                            Text("\(task.peers) 连接")
                            Spacer()
                            Text(task.infoHash.prefix(8))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        if task.state == .checking && task.peers == 0 {
                            Text("DHT 节点 \(dhtNodes) · 正在寻找对等节点；若长时间无速度，可添加自有 Tracker")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        HStack(spacing: 14) {
                            Button {
                                streamTask(task)
                            } label: {
                                Label("边下边播", systemImage: "play.circle")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.accent)
                            }
                            .buttonStyle(.plain)
                            Button {
                                trackerTaskID = task.id
                                trackerInput = ""
                            } label: {
                                Label("添加 Tracker", systemImage: "plus.circle")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.color(for: .bt))
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button {
                                removeTask(task)
                            } label: {
                                Label("移除", systemImage: "trash")
                                    .font(.system(size: 12))
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .alert("添加 Tracker（自有或已授权）", isPresented: Binding(
            get: { trackerTaskID != nil },
            set: { if !$0 { trackerTaskID = nil } }
        )) {
            TextField("http(s):// 或 udp://tracker 地址", text: $trackerInput)
            Button("添加") { submitTracker() }
            Button("取消", role: .cancel) { trackerTaskID = nil }
        } message: {
            Text("App 不内置任何公开 Tracker；仅追加你提供的地址用于发现对等节点。")
        }
    }

    func stateLabel(_ task: TorrentTask) -> String {
        switch task.state {
        case .checking: return task.files.isEmpty ? "获取元数据中" : "校验中"
        case .downloading: return "下载中"
        case .seeding, .completed: return "已完成"
        case .paused: return "已暂停"
        case .error: return "出错"
        }
    }

    func submitTracker() {
        guard let taskID = trackerTaskID else { return }
        defer { trackerTaskID = nil }
        guard let engine = model.btEngine as? LibtorrentEngine else {
            model.showToast("BT 引擎未运行，无法添加 Tracker")
            return
        }
        let url = trackerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        do {
            try engine.addTracker(taskID: taskID, url: url)
            model.showToast("已追加 Tracker 并重新请求 peer")
        } catch {
            model.showToast((error as? LocalizedError)?.errorDescription ?? "Tracker 添加失败")
        }
    }

    var magnetSheet: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 14) {
                Text("粘贴 magnet: 链接（T-01）")
                    .font(.system(size: 14, weight: .semibold))
                TextEditor(text: $magnetInput)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(height: 110)
                    .padding(6)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(10)
                if !model.settings.btAllowed {
                    Label("开始传输前需确认「仅授权内容」（T-06 合规开关，见我的 › 设置）",
                          systemImage: "exclamationmark.shield")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }
                if model.btEngineDegraded {
                    Label("BT 引擎初始化失败，当前为占位模式（任务仅入列不传输）：\(model.btEngineInitError ?? "未知原因")",
                          systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }
                Button {
                    addMagnet()
                } label: {
                    Text("解析并加入任务")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.accent)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(16)
            .navigationTitle("新建 BT 任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showMagnetSheet = false }
                }
            }
        }
    }

    func addMagnet() {
        guard model.settings.btAllowed else {
            model.showToast("请先在「我的 › 播放与 BT 设置」确认仅授权内容")
            return
        }
        let text = magnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                let magnet = try MagnetParser.parse(text)
                let task = try await model.btEngine.add(magnet: magnet, name: nil)
                refreshTaskList()
                showMagnetSheet = false
                magnetInput = ""
                model.showToast("已创建任务：\(task.name.prefix(20))（元数据获取后可起播）")
            } catch {
                model.showToast((error as? LocalizedError)?.errorDescription ?? "磁力链接解析失败")
            }
        }
    }

    /// 边下边播：头尾预载（moov atom 策略）→ 127.0.0.1 byte-range 流起播
    func streamTask(_ task: TorrentTask) {
        guard model.settings.btAllowed else {
            model.showToast("请先确认仅授权内容")
            return
        }
        guard let fileID = task.files.first(where: { $0.isVideo })?.id else {
            model.showToast("元数据未就绪或无视频文件")
            return
        }
        Task { @MainActor in
            do {
                let url = try await model.btEngine.streamURL(taskID: task.id, fileID: fileID)
                playing = StreamTarget(url: url, title: task.name)
            } catch {
                model.showToast((error as? LocalizedError)?.errorDescription ?? "起播失败")
            }
        }
    }

    func removeTask(_ task: TorrentTask) {
        try? model.btEngine.remove(taskID: task.id)
        refreshTaskList()
        model.showToast("已移除任务（保留已下载数据）")
    }
}

/// 文件分享目标（下载页与诊断台共用）
struct ShareURL: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板（U-04：将沙箱导出的 MP4 交给「存储到文件」）
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
