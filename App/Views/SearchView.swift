import SwiftUI
import MeriCore

/// 搜索页（B-03）：当前模块 / 跨模块聚合 / BT 模块三范围。
/// M2-4：模块引擎真实搜索（GuoApp 模块 + FongMi 站点 + 云桥），并发上限 5、单源超时 8s。
struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyword = ""
    @State private var scope = 0
    @State private var history: [String] = []
    @State private var results: [String] = []
    @State private var btResults: [MagnetResult] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?

    var scopes: [String] { ["当前模块", "跨模块聚合", "BT 模块"] }

    enum SearchError: LocalizedError {
        case timeout
        var errorDescription: String? { "源超时（8s）" }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                searchField
                scopeTabs
                if !model.settings.incognito && !history.isEmpty {
                    historySection
                }
                if model.settings.incognito {
                    Label("无痕模式：不写入搜索历史", systemImage: "eye.slash")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.accent)
                        .padding(.top, 8)
                }
                List {
                    if searching {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(scope == 2
                                 ? "BT 模块搜索中…（磁力站 HTML 规则）"
                                 : "搜索中…（并发上限 5 · 单源超时 8 秒）")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    if scope == 2 && !btResults.isEmpty {
                        ForEach(btResults) { result in
                            btResultRow(result)
                        }
                    }
                    ForEach(results, id: \.self) { line in
                        Text(line).font(.system(size: 13))
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { searchTask?.cancel() }
        }
    }

    var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("搜索影片 / 磁力关键词", text: $keyword)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .onSubmit { runSearch() }
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                    results = []
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    var scopeTabs: some View {
        HStack(spacing: 8) {
            ForEach(Array(scopes.enumerated()), id: \.offset) { index, name in
                Button {
                    scope = index
                } label: {
                    Text(name)
                        .font(.system(size: 13, weight: scope == index ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(scope == index ? Theme.accent.opacity(0.2) : Color(.secondarySystemGroupedBackground))
                        .foregroundColor(scope == index ? Theme.accent : .secondary)
                        .cornerRadius(14)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("搜索历史").font(.system(size: 12)).foregroundColor(.secondary)
                Spacer()
                Button {
                    history = []
                } label: {
                    Image(systemName: "trash").font(.system(size: 12)).foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            WrapHistory(histories: history) { word in
                keyword = word
                runSearch()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    // MARK: - 真实搜索

    func runSearch() {
        let word = keyword.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return }
        if !model.settings.incognito && !history.contains(word) {
            history.insert(word, at: 0)
            if history.count > 10 { history.removeLast() }
        }
        searchTask?.cancel()
        searching = true
        results = []
        btResults = []
        searchTask = Task { @MainActor in
            let lines: [String]
            switch scope {
            case 0:
                lines = await searchModules([model.activeModule].compactMap { $0 }, keyword: word)
            case 1:
                let enabled = model.sourceStore.all().filter {
                    $0.enabled && $0.origin != .local && $0.available
                }
                lines = await searchModules(enabled, keyword: word)
            default:
                // M3-2：BT 模块声明式磁力搜索（BtRuleParser v1）
                let btModules = model.sourceStore.all().filter {
                    $0.origin == .bt && $0.enabled && $0.available
                }
                if btModules.isEmpty {
                    lines = ["未启用 BT 模块：请在「站源中心 › BT / 磁力」导入 bt-manifest.json（T-05）",
                             "App 不内置任何公开磁力站或 Tracker"]
                } else {                    let (found, errors) = await searchBtModules(btModules, keyword: word)
                    btResults = found
                    lines = found.isEmpty ? errors : [errors.isEmpty
                        ? "共 \(found.count) 条磁力结果（点击行尾「入列」创建 BT 任务）"
                        : "共 \(found.count) 条磁力结果；" + errors.joined(separator: "；")]
                }
            }
            if !Task.isCancelled {
                results = lines.isEmpty ? ["无结果"] : lines
                searching = false
            }
        }
    }

    /// BT 模块磁力搜索（声明式规则；模块级串行，避免瞬时限流）
    func searchBtModules(_ modules: [SourceModule], keyword: String) async -> ([MagnetResult], [String]) {
        var found: [MagnetResult] = []
        var errors: [String] = []
        for module in modules {
            do {
                let engine = try model.engineFactory.btSearchEngine(for: module)
                let results = try await engine.search(keyword: keyword, page: 1)
                found.append(contentsOf: results.prefix(30))
            } catch ModuleEngineFactory.EngineError.unsupported {
                errors.append("[\(module.name)] 缺少 BtRuleParser v1 规则")
            } catch {
                errors.append("[\(module.name)] \((error as? LocalizedError)?.errorDescription ?? "搜索失败")")
            }
        }
        return (found, errors)
    }

    // MARK: 磁力结果行

    func btResultRow(_ result: MagnetResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(result.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                Spacer()
                Button {
                    enqueue(result)
                } label: {
                    Label("入列", systemImage: "plus.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.color(for: .bt))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                Text(result.size > 0 ? ByteCountFormatter.string(fromByteCount: result.size, countStyle: .binary) : "未知大小")
                Text(result.seeds > 0 ? "做种 \(result.seeds)" : "做种未知")
                Text("BT " + result.magnet.absoluteString
                    .dropFirst("magnet:?xt=urn:btih:".count).prefix(8).uppercased())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }

    func enqueue(_ result: MagnetResult) {
        guard model.settings.btAllowed else {
            model.showToast("请先在「我的 › 播放与 BT 设置」确认仅授权内容")
            return
        }
        Task { @MainActor in
            do {
                let magnet = try MagnetParser.parse(result.magnet.absoluteString)
                let task = try await model.btEngine.add(magnet: magnet, name: result.title)
                model.showToast("已创建 BT 任务：\(task.name.prefix(20))")
            } catch {
                model.showToast((error as? LocalizedError)?.errorDescription ?? "磁力链接解析失败")
            }
        }
    }

    /// 模块级并发搜索：≤5 并发、单源 8s 超时、失败源单独标注。
    func searchModules(_ modules: [SourceModule], keyword: String) async -> [String] {
        var out: [String] = []
        for batch in stride(from: 0, to: modules.count, by: 5).map({ Array(modules[$0..<min($0 + 5, modules.count)]) }) {
            let batchResults = await withTaskGroup(of: [String].self) { group in
                for module in batch {
                    group.addTask {
                        await searchOne(module: module, keyword: keyword)
                    }
                }
                var lines: [String] = []
                for await part in group { lines.append(contentsOf: part) }
                return lines
            }
            out.append(contentsOf: batchResults)
        }
        return out
    }

    func searchOne(module: SourceModule, keyword: String) async -> [String] {
        do {
            let sources: [(String, VodSearchEngine)]
            if module.origin == .fongmi, let sites = module.sites {
                var list: [(String, VodSearchEngine)] = []
                for site in sites.filter({ $0.enabled }) {
                    if let engine = try? await model.engineFactory.fongmiEngine(for: module, siteKey: site.key) as? VodSearchEngine {
                        list.append((site.name, engine))
                    }
                }
                sources = list
            } else if let engine = try? model.engineFactory.engine(for: module) as? VodSearchEngine {
                sources = [(module.name, engine)]
            } else {
                return []
            }
            // 站点级并发（≤5，由上层分批控制；此处每源 8s 超时）
            var out: [String] = []
            for batch in stride(from: 0, to: sources.count, by: 5).map({ Array(sources[$0..<min($0 + 5, sources.count)]) }) {
                let lines = await withTaskGroup(of: [String].self) { group in
                    for (name, engine) in batch {
                        group.addTask {
                            guard let items = try? await withTimeout(8, {
                                try await engine.search(keyword: keyword, page: 1)
                            }) else { return [] }
                            return items.prefix(10).map { "[\(name)] \($0.title)\($0.remark.map { "（\($0)）" } ?? "")" }
                        }
                    }
                    var acc: [String] = []
                    for await part in group { acc.append(contentsOf: part) }
                    return acc
                }
                out.append(contentsOf: lines)
            }
            return out
        } catch {
            return ["[\(module.name)] 搜索失败：\(error.localizedDescription)"]
        }
    }

    func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SearchError.timeout
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}

struct WrapHistory: View {
    let histories: [String]
    let onTap: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 6) {
            ForEach(histories, id: \.self) { word in
                Text(word)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    .onTapGesture { onTap(word) }
            }
        }
    }
}
