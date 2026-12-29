import SwiftUI
import MeriCore

/// 站源中心 Sheet（S-04）：四类来源分组、组合筛选、启停、数量统计与导入入口。
struct SourceCenterSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var kindSegment = 0
    @State private var originFilter: OriginType?
    @State private var enabledFilter = 0
    @State private var importTarget: ImportKind?

    enum ImportKind: String, Identifiable {
        case fongmi, guoapp, bt
        var id: String { rawValue }
    }

    var kinds: [String] { ["在线点播", "直播", "BT / 磁力"] }

    var body: some View {
        NavigationView {
            SourceCenterContent(
                kindSegment: $kindSegment,
                originFilter: $originFilter,
                enabledFilter: $enabledFilter,
                onImport: { kind in importTarget = kind }
            )
            .environmentObject(model)
            .navigationTitle("站源中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { model.showSourceCenter = false }
                }
            }
            .sheet(item: $importTarget) { kind in
                Group {
                    switch kind {
                    case .fongmi: ImportFongMiView()
                    case .guoapp: ImportGuoAppView()
                    case .bt: ImportBTView()
                    }
                }
                .environmentObject(model)
            }
        }
    }
}

/// 站源内容（Sheet 与「我的 › 站源中心」复用）
struct SourceCenterContent: View {
    @EnvironmentObject var model: AppModel
    @Binding var kindSegment: Int
    @Binding var originFilter: OriginType?
    @Binding var enabledFilter: Int
    var onImport: (SourceCenterSheet.ImportKind) -> Void

    var kinds: [String] { ["在线点播", "直播", "BT / 磁力"] }
    var enabledFilters: [String] { ["全部", "已启用", "已停用"] }

    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: $kindSegment) {
                ForEach(Array(kinds.enumerated()), id: \.offset) { index, name in
                    Text(name).tag(index)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.top, 10)

            originStats

            // 三类导入入口常驻（§4.2-1）：避免切分段时按钮跳动与文字截断；
            // BT 清单为独立来源类型（T-05），任意分段均可导入，导入后自动切到 BT / 磁力。
            HStack(spacing: 8) {
                importButton("FongMi 订阅", color: Theme.color(for: .fongmi), icon: "arrow.down.doc") {
                    onImport(.fongmi)
                    kindSegment = 0
                }
                importButton("GuoApp 模块", color: Theme.color(for: .guoapp), icon: "shippingbox") {
                    onImport(.guoapp)
                }
                importButton("BT 清单", color: Theme.color(for: .bt), icon: "magnet") {
                    onImport(.bt)
                    kindSegment = 2
                }
            }
            .padding(.horizontal, 14)

            filterBar

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(filteredModules) { module in
                        SourceModuleRow(
                            module: module,
                            onToggle: { newValue in
                                model.mutateStore { $0.setEnabled(newValue, moduleID: module.id) }
                                model.showToast("\(module.name)：\(newValue ? "已启用" : "已停用")")
                                if newValue { model.setActive(module) }
                            },
                            onDomain: {
                                let count = model.sourceStore.module(id: module.id)?.hosts.count ?? 0
                                model.showToast("域名白名单共 \(count) 个（管理见「我的 › 权限与域名」）")
                            },
                            onDetect: {
                                detect(module)
                            }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 20)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    var originStats: some View {
        HStack(spacing: 8) {
            ForEach(OriginType.allCases, id: \.self) { origin in
                let count = model.sourceStore.counts()[origin] ?? (0, 0)
                Button {
                    originFilter = originFilter == origin ? nil : origin
                } label: {
                    VStack(spacing: 3) {
                        Text(origin.label)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                        Text("\(count.enabled)/\(count.total)")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        originFilter == origin
                            ? Theme.color(for: origin).opacity(0.2)
                            : Color(.secondarySystemGroupedBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Theme.color(for: origin).opacity(originFilter == origin ? 1 : 0.25), lineWidth: originFilter == origin ? 1.5 : 0)
                    )
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
    }

    var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(Array(enabledFilters.enumerated()), id: \.offset) { index, name in
                Button {
                    enabledFilter = index
                } label: {
                    Text(name)
                        .font(.system(size: 12, weight: enabledFilter == index ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(enabledFilter == index ? Theme.accent.opacity(0.2) : Color(.secondarySystemGroupedBackground))
                        .foregroundColor(enabledFilter == index ? Theme.accent : .secondary)
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
    }

    var filteredModules: [SourceModule] {
        let kindTargets: Set<ModuleKind> = kindSegment == 0 ? [.vod] : kindSegment == 1 ? [.live] : [.bt]
        return model.sourceStore.all().filter { module in
            // 本地能力只出现在 BT / 磁力分段
            guard kindTargets.contains(module.kind) else { return false }
            if let f = originFilter, module.origin != f { return false }
            switch enabledFilter {
            case 1: return module.enabled
            case 2: return !module.enabled
            default: return true
            }
        }
    }

    func detect(_ module: SourceModule) {
        switch module.engine {
        case .quickjsSandbox:
            model.showToast("预检：main.js 已就绪，QuickJS 沙箱可执行（M2 接入运行时）")
        case .nativeDeclared:
            model.showToast("预检：声明式模块，编译期解析器匹配")
        case .cloudBridge:
            model.showToast("预检：含 JAR 站点，需云桥或等价模块（§3.4）")
        case .builtin:
            model.showToast("本地能力：支持 magnet: / .torrent 直接打开")
        }
    }
}

struct DomainListSheet: View {
    @EnvironmentObject var model: AppModel
    let moduleID: String
    var module: SourceModule? { model.sourceStore.module(id: moduleID) }

    var body: some View {
        List {
            ForEach(module?.hosts ?? [], id: \.self) { host in
                HStack {
                    Text(host).font(.system(size: 13, design: .monospaced))
                    Spacer()
                    if model.settings.revokedHosts[host] != nil {
                        Text("已撤销").font(.system(size: 11)).foregroundColor(.red)
                    }
                }
            }
        }
        .navigationTitle("域名白名单")
    }
}

// MARK: - 导入页（紫色 GuoApp / 蓝色 FongMi / 青色 BT）

/// GuoApp 模块导入（S-02）：选择 zip / 粘贴 manifest JSON + main.js / URL → 预检 → 权限审核 → 导入。
struct ImportGuoAppView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var manifestText = ""
    @State private var mainJSText = ""
    @State private var preview: SourceModule?
    @State private var errorText: String?
    @State private var reviewed = false
    @State private var sourceURL: String?
    @State private var showZipImporter = false
    @State private var zipName: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header(color: Theme.color(for: .guoapp),
                           title: "导入 GuoApp 站源模块",
                           desc: "支持上传 zip（manifest.json + main.js 完整安装）/ 清单 URL / 扫码。main.js 将在 QuickJS-NG 沙箱（无 JIT、无文件/进程能力）解释执行，网络仅经域名白名单。")

                    Button {
                        showZipImporter = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.zipper")
                            Text(zipName.map { "已选择：\($0)（点击更换）" }
                                 ?? "上传 GuoApp .zip 文件（自动解出 manifest.json + main.js）")
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.color(for: .guoapp).opacity(0.16))
                        .foregroundColor(Theme.color(for: .guoapp))
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Theme.color(for: .guoapp).opacity(0.5), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    fieldLabel("manifest.json 内容（或 .zip 下载链接）")
                    CodeTextEditor($manifestText, height: 130, mono: true)

                    fieldLabel("main.js 内容（可选：纯配置模块走声明式解析器）")
                    CodeTextEditor($mainJSText, height: 110, mono: true)

                    if let errorText {
                        Label(errorText, systemImage: "xmark.octagon")
                            .font(.system(size: 12))
                            .foregroundColor(.red)
                    }

                    if let preview {
                        previewCard(preview)
                    }

                    Button {
                        precheck()
                    } label: {
                        Text("解析预检")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.accent)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)

                    if preview != nil {
                        Toggle("已确认该模块的域名白名单与能力范围（S-07 权限审核）",
                               isOn: $reviewed)
                            .font(.system(size: 12))
                            .tint(Theme.accent)

                        Button {
                            install()
                        } label: {
                            Text("确认导入")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(reviewed ? Theme.color(for: .guoapp) : Color.secondary.opacity(0.3))
                                .foregroundColor(reviewed ? .white : .secondary)
                                .cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                        .disabled(!reviewed)
                    }
                }
                .padding(16)
            }
            .navigationTitle("导入 GuoApp 模块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        // 使用 UIKit UIDocumentPicker（asCopy: true），由当前最上层 Sheet 呈现，
        // 规避 SwiftUI .fileImporter 在嵌套 Sheet 内点选无响应与 security-scope 问题。
        .sheet(isPresented: $showZipImporter) {
            ZipDocumentPicker(
                onPick: { url in
                    model.pickedZipURL = url
                    showZipImporter = false
                },
                onCancel: { showZipImporter = false }
            )
        }
        .meriOnChange(of: model.pickedZipURL) { url in
            if let url {
                model.pickedZipURL = nil
                importZipFile(url)
            }
        }
    }

    /// 从用户选择的 .zip 中解出 manifest.json 与 main.js，填入编辑区并自动预检。
    func importZipFile(_ url: URL) {
        errorText = nil
        preview = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let archive = try ZipArchiveReader.extractGuoAppModule(from: data)
            guard let manifestString = String(data: archive.manifest, encoding: .utf8) else {
                throw ZipArchiveError.corruptedEntry(archive.manifestPath)
            }
            manifestText = manifestString
            mainJSText = archive.mainJS.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            sourceURL = nil
            zipName = url.lastPathComponent
            precheck()
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            errorText = "zip 导入失败：\(reason)"
        }
    }

    func precheck() {
        errorText = nil
        preview = nil
        Task { @MainActor in
            do {
                var manifestBody = manifestText.trimmingCharacters(in: .whitespacesAndNewlines)
                var jsBody = mainJSText.trimmingCharacters(in: .whitespacesAndNewlines)
                sourceURL = nil
                if ImportFetcher.isImportURL(manifestBody) {
                    let originalURL = manifestBody
                    let downloaded = try await ImportFetcher.loadData(
                        originalURL, maxBytes: ImportFetcher.zipMaxBytes)
                    if ZipArchiveReader.isZip(downloaded) {
                        let archive = try ZipArchiveReader.extractGuoAppModule(from: downloaded)
                        guard let manifestString = String(data: archive.manifest, encoding: .utf8) else {
                            throw ZipArchiveError.corruptedEntry(archive.manifestPath)
                        }
                        manifestText = manifestString
                        mainJSText = archive.mainJS.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        manifestBody = manifestString.trimmingCharacters(in: .whitespacesAndNewlines)
                        jsBody = mainJSText.trimmingCharacters(in: .whitespacesAndNewlines)
                        // zip 地址不能直接当作 main.js 在线更新源
                        sourceURL = nil
                        zipName = URL(string: originalURL)?.lastPathComponent
                    } else {
                        manifestBody = String(data: downloaded, encoding: .utf8)
                            ?? String(data: downloaded, encoding: .isoLatin1) ?? ""
                        manifestText = manifestBody
                        sourceURL = originalURL
                    }
                }
                if ImportFetcher.isImportURL(jsBody) {
                    jsBody = try await ImportFetcher.load(jsBody)
                    mainJSText = jsBody
                }
                guard let data = manifestBody.data(using: .utf8), !manifestBody.isEmpty else {
                    errorText = "manifest 内容为空"
                    return
                }
                let manifest = try GuoAppManifestParser.parse(data, hasMainJS: !jsBody.isEmpty)
                let caps = GuoAppManifestParser.capabilities(of: manifest)
                model.showToast("能力：\(caps.names.joined(separator: " / "))")
                preview = SourceModule(
                    id: manifest.id, name: manifest.name, version: manifest.version,
                    origin: .guoapp, kind: manifest.type == "live" ? .live : .vod,
                    api: manifest.api, hosts: manifest.hosts, adult: manifest.adult,
                    enabled: false, available: true,
                    compatibilityBadge: "能力 \(caps.names.count)/4",
                    engine: jsBody.isEmpty ? .nativeDeclared : .quickjsSandbox
                )
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    func install() {
        let result = model.importGuoApp(
            manifestData: manifestText.data(using: .utf8) ?? Data(),
            mainJS: mainJSText.isEmpty ? nil : Data(mainJSText.utf8),
            updateURL: sourceURL
        )
        switch result {
        case .success(let module):
            model.showToast("已导入：\(module.name) v\(module.version)")
            dismiss()
        case .failure(let error):
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}

/// FongMi 订阅导入（S-01/S-03）：粘贴 URL 或 JSON → 预检分流报告。
struct ImportFongMiView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var nameText = ""
    @State private var bodyText = ""
    @State private var report: String?
    @State private var errorText: String?
    @State private var sourceURL: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header(color: Theme.color(for: .fongmi),
                           title: "导入 FongMi 订阅",
                           desc: "粘贴 VodConfig URL 或 JSON。自动剔除 // 注释、识别 spider md5，并逐站点标注引擎：Vod-HTTP / JS-Spider / 需云桥。")

                    fieldLabel("订阅名称")
                    TextField("如：我的订阅", text: $nameText)
                        .textFieldStyle(.roundedBorder)

                    fieldLabel("VodConfig URL 或 JSON 内容")
                    CodeTextEditor($bodyText, height: 140, mono: true)

                    if let errorText {
                        Label(errorText, systemImage: "xmark.octagon")
                            .font(.system(size: 12)).foregroundColor(.red)
                    }
                    if let report {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("预检报告").font(.system(size: 13, weight: .semibold))
                            Text(report)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    }

                    Button {
                        runImport()
                    } label: {
                        Text("解析并导入")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.accent)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .navigationTitle("导入 FongMi 订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    func runImport() {
        errorText = nil
        report = nil
        let text = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            errorText = "内容为空"
            return
        }
        let name = nameText.isEmpty ? "FongMi 订阅" : nameText
        if ImportFetcher.isImportURL(text) {
            sourceURL = text
            Task { @MainActor in
                do {
                    let fetched = try await ImportFetcher.load(text)
                    bodyText = fetched
                    doImport(fetched, name: name)
                } catch {
                    errorText = (error as? LocalizedError)?.errorDescription ?? "订阅拉取失败"
                }
            }
            return
        }
        sourceURL = nil
        doImport(text, name: name)
    }

    func doImport(_ text: String, name: String) {
        switch model.importFongMi(text: text, name: name, updateURL: sourceURL) {
        case .success(let module):
            let sites = module.sites ?? []
            let byEngine = Dictionary(grouping: sites, by: { $0.engine })
            var lines = ["站点总数：\(sites.count)"]
            for engine in [SiteEngine.vodHTTP, .jsSpider, .needCloudBridge, .incompatible] {
                if let list = byEngine[engine], !list.isEmpty {
                    lines.append("\(engine.badge)：\(list.count) 站")
                }
            }
            if let lives = module.liveSources, !lives.isEmpty {
                lines.append("远端直播订阅：\(lives.count) 组")
            }
            if let groupCount = module.liveGroups?.count, groupCount > 0 {
                lines.append("内嵌直播分组：\(groupCount) 组")
            }
            report = lines.joined(separator: "\n")
            model.showToast("已导入订阅：\(name)")
            dismiss()
        case .failure(let error):
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}

/// BT 模块导入（T-05，青色）：清单 URL / 本地 bt-manifest.json。
struct ImportBTView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var manifestText = ""
    @State private var errorText: String?
    @State private var report: String?
    @State private var sourceURL: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header(color: Theme.color(for: .bt),
                           title: "导入 BT 模块清单",
                           desc: "MeriPlay 自有 bt-manifest.json（schema v1），与 GuoApp 模块是独立来源类型。仅支持用户自建/获授权站点；App 不内置任何公开磁力站或 Tracker。")

                    fieldLabel("bt-manifest.json 内容")
                    CodeTextEditor($manifestText, height: 150, mono: true)

                    if let errorText {
                        Label(errorText, systemImage: "xmark.octagon")
                            .font(.system(size: 12)).foregroundColor(.red)
                    }
                    if let report {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("预检").font(.system(size: 13, weight: .semibold))
                            Text(report).font(.system(size: 12)).foregroundColor(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    }

                    Button {
                        runImport()
                    } label: {
                        Text("解析并导入")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Theme.accent)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .navigationTitle("导入 BT 模块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    func runImport() {
        errorText = nil
        report = nil
        let text = manifestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            errorText = "清单内容为空"
            return
        }
        sourceURL = ImportFetcher.isImportURL(text) ? text : nil
        Task { @MainActor in
            do {
                let body = ImportFetcher.isImportURL(text) ? try await ImportFetcher.load(text) : text
                if ImportFetcher.isImportURL(text) { manifestText = body }
                guard let data = body.data(using: .utf8) else {
                    errorText = "清单内容为空"
                    return
                }
                switch model.importBT(manifestData: data, updateURL: sourceURL) {
                case .success(let module):
                    report = "搜索入口：\(module.btSearch?.url ?? "-")\n域名白名单：\(module.hosts.joined(separator: ", "))"
                    model.showToast("已导入 BT 模块：\(module.name)")
                    dismiss()
                case .failure(let error):
                    errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                }
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "清单拉取失败"
            }
        }
    }
}

// MARK: - 共用小组件

extension View {
    func header(color: Color, title: String, desc: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 17, weight: .bold))
            Text(desc)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(color.opacity(0.12))
        .cornerRadius(14)
    }
}

func fieldLabel(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 13, weight: .medium))
}

struct CodeTextEditor: View {
    @Binding var text: String
    let height: CGFloat
    var mono = false

    init(_ text: Binding<String>, height: CGFloat, mono: Bool = false) {
        _text = text
        self.height = height
        self.mono = mono
    }

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12, design: mono ? .monospaced : .default))
            .frame(height: height)
            .padding(4)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(10)
    }
}

func importButton(_ title: String, color: Color, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 15))
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(color.opacity(0.15))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.6), lineWidth: 1))
        .foregroundColor(color)
        .cornerRadius(12)
    }
    .buttonStyle(.plain)
}

func previewCard(_ module: SourceModule) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
            Text(module.name).font(.system(size: 15, weight: .semibold))
            OriginBadge(origin: module.origin, compact: true)
            Spacer()
            Text("v\(module.version)").font(.system(size: 12)).foregroundColor(.secondary)
        }
        if !module.hosts.isEmpty {
            Text("域名白名单：\(module.hosts.joined(separator: ", "))")
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.secondary)
        }
        if module.adult {
            Label("限制级模块：默认禁用，启用需在「权限与域名」二次确认",
                  systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundColor(.orange)
        }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemGroupedBackground))
    .cornerRadius(12)
}
