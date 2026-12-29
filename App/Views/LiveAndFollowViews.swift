import SwiftUI
import Foundation
import MeriCore

/// 直播页（L-01 / M4-2）：内嵌分组 + 远端 M3U/TXT 拉取与缓存 + 频道号选台 + 线路起播。
/// M5-2：支持 EPG 节目单（XMLTV / JSON）。
struct LiveView: View {
    @EnvironmentObject var model: AppModel
    @State private var groups: [LiveGroup] = []
    @State private var selectedGroup = 0
    @State private var filterText = ""
    @State private var loading = false
    @State private var loadError: String?
    @State private var activeChannel: Channel?
    @State private var playing: LivePlayTarget?
    @State private var epgPrograms: [EPGProgram] = []
    @State private var epgLoading = false
    @State private var epgSourceID: String?

    struct LivePlayTarget: Identifiable {
        let id = UUID()
        let source: MediaSource
        let title: String
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                filterField
                if loading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在拉取直播列表…").font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 10)
                }
                if let loadError {
                    Text(loadError)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 14)
                }
                if groups.isEmpty {
                    emptyState
                } else {
                    HStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                    Button {
                                        selectedGroup = index
                                        filterText = ""
                                        loadEPGIfNeeded(for: group.channels.first)
                                    } label: {
                                        Text(group.name)
                                            .font(.system(size: 13, weight: selectedGroup == index ? .semibold : .regular))
                                            .padding(.vertical, 12)
                                            .frame(maxWidth: .infinity)
                                            .background(selectedGroup == index ? Theme.accent.opacity(0.15) : Color.clear)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 96)

                        VStack(spacing: 0) {
                            epgBanner
                            List(displayChannels, id: \.channel.id) { entry in
                                Button {
                                    activeChannel = entry.channel
                                    loadEPGIfNeeded(for: entry.channel)
                                } label: {
                                    HStack {
                                        Text(String(format: "%03d", entry.number))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                        Text(entry.channel.name).font(.system(size: 14))
                                        Spacer()
                                        if entry.channel.urls.count > 1 {
                                            Text("\(entry.channel.urls.count) 线路")
                                                .font(.system(size: 11))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .listStyle(.plain)
                        }
                    }
                    .navigationTitle("直播")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .onAppear(perform: reload)
        .meriOnChange(of: model.activeModuleID) { _ in reload() }
        .meriOnChange(of: model.storeRevision) { _ in reload() }
        .sheet(item: $activeChannel) { channel in
            linePicker(channel)
                .environmentObject(model)
        }
        .fullScreenCover(item: $playing) { target in
            NavigationView {
                PlayerScreen(source: target.source, isLive: true)
                    .environmentObject(model)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { playing = nil }
                        }
                    }
            }
        }
    }

    var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("搜索频道名或输入频道号（如 001）", text: $filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            Button {
                reload()
            } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 13))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(10)
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    /// 全局编号列表（频道号选台，M5-2）
    var numberedChannels: [(number: Int, groupName: String, channel: Channel)] {
        var out: [(number: Int, groupName: String, channel: Channel)] = []
        var index = 1
        for group in groups {
            for channel in group.channels {
                out.append((index, group.name, channel))
                index += 1
            }
        }
        return out
    }

    var displayChannels: [(number: Int, groupName: String, channel: Channel)] {
        let query = filterText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            let safeIndex = min(selectedGroup, max(groups.count - 1, 0))
            let currentNames = Set(groups.indices.contains(safeIndex) ? groups[safeIndex].channels.map(\.id) : [])
            return numberedChannels.filter { currentNames.contains($0.channel.id) }
        }
        if let number = Int(query) {
            return numberedChannels.filter { $0.number == number }
        }
        return numberedChannels.filter { $0.channel.name.localizedCaseInsensitiveContains(query) }
    }

    @ViewBuilder
    var epgBanner: some View {
        if epgLoading {
            HStack(spacing: 6) {
                ProgressView()
                Text("加载节目单…").font(.system(size: 11)).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemGroupedBackground))
        } else if let current = EPGParser.currentAndNext(epgPrograms).current {
            VStack(alignment: .leading, spacing: 2) {
                Text("正在播出：\(current.title)").font(.system(size: 12, weight: .medium))
                if let next = EPGParser.currentAndNext(epgPrograms).next {
                    Text("接下来：\(next.title)").font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.accent.opacity(0.1))
        }
    }

    @ViewBuilder
    func linePicker(_ channel: Channel) -> some View {
        List {
            Section(channel.name) {
                ForEach(Array(channel.urls.enumerated()), id: \.offset) { _, line in
                    Button {
                        activeChannel = nil
                        playing = LivePlayTarget(
                            source: MediaSource(
                                url: line.url,
                                format: .infer(urlString: line.url.absoluteString),
                                title: "\(channel.name) · \(line.line)"
                            ),
                            title: channel.name
                        )
                    } label: {
                        HStack {
                            Text(line.line).font(.system(size: 14))
                            Spacer()
                            Image(systemName: "play.circle").foregroundColor(Theme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("选择线路")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { activeChannel = nil }
            }
        }
    }

    @ViewBuilder
    var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tv")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("暂无直播源")
                .font(.system(size: 15, weight: .semibold))
            Text("在站源中心导入含 lives 配置的 FongMi 订阅或 M3U / TXT 直播源，频道列表将按白名单自动拉取")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.showSourceCenter = true
            } label: {
                Text("打开站源中心")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.accent)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("直播")
    }

    // MARK: - 远端拉取与缓存（M4-2）

    struct RemoteTask: Sendable {
        let moduleID: String
        let hosts: [String]
        let name: String
        let url: URL
        let epgURL: URL?
        let cacheKey: String
    }

    func cacheDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("live", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func cacheFile(_ key: String) -> URL {
        cacheDir().appendingPathComponent("\(key).txt")
    }

    /// 纯文本解析，不访问任何 UI 状态；声明 nonisolated 以便在并发子任务中直接调用
    nonisolated static func parseLiveText(_ text: String, prefix: String) -> [LiveGroup] {
        let parsed = LiveTextParser.isM3U(text) ? LiveTextParser.parseM3U(text) : LiveTextParser.parseTXT(text)
        return parsed.map { group in
            let channels = group.channels.map { ch -> Channel in
                var copy = ch
                copy.id = "\(prefix)::\(ch.id)"
                return copy
            }
            return LiveGroup(id: "\(prefix)::\(group.id)", name: group.name, channels: channels)
        }
    }

    func reload() {
        loading = true
        loadError = nil
        Task { @MainActor in
            defer { loading = false }
            let modules = model.sourceStore.all().filter { $0.enabled && $0.available }
            var collected: [LiveGroup] = []
            var tasks: [RemoteTask] = []
            for module in modules {
                for group in module.liveGroups ?? [] {
                    let channels = group.channels.map { ch -> Channel in
                        var copy = ch
                        copy.id = "\(module.id)::\(ch.id)"
                        return copy
                    }
                    collected.append(LiveGroup(id: "\(module.id)::\(group.id)", name: group.name, channels: channels))
                }
                for (index, source) in (module.liveSources ?? []).enumerated() {
                    for url in source.urls {
                        let key = String(SHA256.hex(Data("\(module.id)|\(index)|\(url.absoluteString)".utf8)).prefix(16))
                        tasks.append(RemoteTask(
                            moduleID: module.id, hosts: module.hosts, name: source.name,
                            url: url, epgURL: source.epgURL, cacheKey: key))
                    }
                }
            }

            var failures: [String] = []
            // 仅向子任务传递 Sendable 局部量，避免捕获非 Sendable 的 SwiftUI View self
            let network = self.model.network
            let cacheRoot = self.cacheDir()
            for batch in stride(from: 0, to: tasks.count, by: 4)
                .map({ Array(tasks[$0..<min($0 + 4, tasks.count)]) }) {
                let parts = await withTaskGroup(of: ([LiveGroup], String).self) { group in
                    for task in batch {
                        group.addTask {
                            let whitelist = HostsWhitelist(hosts: task.hosts)
                            let file = cacheRoot.appendingPathComponent("\(task.cacheKey).txt")
                            do {
                                let (data, response) = try await network.fetch(
                                    url: task.url, whitelist: whitelist)
                                guard (200..<300).contains(response.statusCode) else {
                                    throw URLError(.badServerResponse)
                                }
                                let text = String(data: data, encoding: .utf8)
                                    ?? String(data: data, encoding: .isoLatin1) ?? ""
                                try? text.write(to: file, atomically: true, encoding: .utf8)
                                return (LiveView.parseLiveText(text, prefix: task.cacheKey), "")
                            } catch {
                                if let cached = try? String(contentsOf: file, encoding: .utf8) {
                                    return (LiveView.parseLiveText(cached, prefix: task.cacheKey), "缓存")
                                }
                                return ([], "[\(task.name)] \((error as? LocalizedError)?.errorDescription ?? "拉取失败")")
                            }
                        }
                    }
                    var out: [([LiveGroup], String)] = []
                    for await part in group { out.append(part) }
                    return out
                }
                for (items, message) in parts {
                    collected.append(contentsOf: items)
                    if !message.isEmpty { failures.append(message) }
                }
            }
            groups = mergeGroups(collected)
            selectedGroup = min(selectedGroup, max(groups.count - 1, 0))
            if !failures.isEmpty {
                loadError = "部分直播源未更新（\(failures.prefix(2).joined(separator: "；"))）"
            }
            if let first = groups.first?.channels.first { loadEPGIfNeeded(for: first) }
        }
    }

    /// 同名分组合并、频道按 id 去重
    func mergeGroups(_ input: [LiveGroup]) -> [LiveGroup] {
        var order: [String] = []
        var byName: [String: [String: Channel]] = [:]
        for group in input {
            if byName[group.name] == nil {
                byName[group.name] = [:]
                order.append(group.name)
            }
            for ch in group.channels {
                byName[group.name]?[ch.id] = ch
            }
        }
        return order.compactMap { name in
            let channels = (byName[name] ?? [:]).values.sorted { $0.name < $1.name }
            return channels.isEmpty ? nil : LiveGroup(id: "merged:\(name)", name: name, channels: channels)
        }
    }

    // MARK: - EPG（M5-2）

    func loadEPGIfNeeded(for channel: Channel?) {
        guard let channel, let epg = channel.epgURL else {
            epgPrograms = []
            epgSourceID = nil
            return
        }
        if epgSourceID == channel.id { return }
        epgSourceID = channel.id
        epgLoading = true
        let whitelist = HostsWhitelist(hosts: model.sourceStore.all().flatMap { $0.hosts })
        Task { @MainActor in
            defer { epgLoading = false }
            do {
                let client = EPGClient(network: model.network)
                epgPrograms = try await client.fetch(url: epg, whitelist: whitelist,
                                                    fallbackChannelID: channel.id)
            } catch {
                epgPrograms = []
            }
        }
    }
}

/// 追剧页（U-01 / M4-3）：跨源统一 ID，按「有更新 / 全部追剧」筛选。
struct FollowView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter = 0

    var filters: [String] { ["有更新", "全部追剧"] }
    var entries: [FollowEntry] {
        let all = model.playbackStore.allFollows()
        return filter == 0 ? all.filter { $0.hasUpdate } : all
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(Array(filters.enumerated()), id: \.offset) { index, name in
                        Button {
                            filter = index
                        } label: {
                            Text(name)
                                .font(.system(size: 13, weight: filter == index ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(filter == index ? Theme.accent.opacity(0.2) : Color(.secondarySystemGroupedBackground))
                                .foregroundColor(filter == index ? Theme.accent : .secondary)
                                .cornerRadius(14)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(14)

                if entries.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "heart")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary)
                        Text(filter == 0 ? "暂无更新" : "还没有追剧")
                            .font(.system(size: 15, weight: .semibold))
                        Text("在影片详情页点「追剧」即可按统一 ID <源ID>::<条目ID> 保存，切换站源不丢失")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(entries) { entry in
                            followRow(entry)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("追剧")
            .navigationBarTitleDisplayMode(.inline)
        }
        .meriOnChange(of: model.historyRevision) { _ in }
    }

    @ViewBuilder
    func followRow(_ entry: FollowEntry) -> some View {
        let item = MediaItem(
            sourceId: entry.sourceId, originId: entry.originId,
            title: entry.title, cover: entry.coverURL, remark: entry.remark)
        HStack(spacing: 10) {
            if let module = model.sourceStore.module(id: entry.sourceId) {
                NavigationLink {
                    DetailView(module: module, siteKey: entry.siteKey, item: item)
                } label: {
                    followRowContent(entry)
                }
                .buttonStyle(.plain)
            } else {
                followRowContent(entry)
            }
            Button {
                model.playbackStore.removeFollow(id: entry.id)
                model.notifyHistoryChanged()
                model.showToast("已取消追剧：\(entry.title)")
            } label: {
                Image(systemName: "xmark.circle").font(.system(size: 13)).foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    func followRowContent(_ entry: FollowEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Spacer()
                if entry.hasUpdate {
                    Text("有更新").font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.2))
                        .foregroundColor(Theme.accent).cornerRadius(6)
                }
            }
            if let remark = entry.remark {
                Text(remark).font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
    }
}
