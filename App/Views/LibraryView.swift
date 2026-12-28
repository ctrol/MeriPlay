import SwiftUI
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
    @State private var refreshTimer: Timer?

    struct StreamTarget: Identifiable {
        let id = UUID()
        let url: URL
        let title: String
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
    }

    // MARK: - 观看记录（U-02）

    var watchHistory: some View {
        List {
            Section("今天") {
                Text("暂无记录")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            if model.settings.incognito {
                Section {
                    Label("无痕模式已开启：本会话不写入历史", systemImage: "eye.slash")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.accent)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    var downloads: some View {
        List {
            Section {
                Text("下载（U-04）为 P1：HLS 合并本地 mp4 后经「共享文件」导出；仅限合法授权内容")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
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
                            Text(task.state.rawValue)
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
                        HStack(spacing: 16) {
                            Button {
                                streamTask(task)
                            } label: {
                                Label("边下边播", systemImage: "play.circle")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.accent)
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
                    Label("BT 引擎初始化失败，当前为占位模式（任务仅入列不传输）",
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
