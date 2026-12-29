import SwiftUI
import UIKit
import MeriCore

/// 站源中心 Sheet：按来源类型分组（FongMi 订阅 / GuoApp 模块 / BT 模块 / 本地能力），
/// 每组说明 + 导入入口 + 已装列表对齐呈现。
struct SourceCenterSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var importTarget: ImportKind?

    enum ImportKind: String, Identifiable {
        case fongmi, guoapp, bt
        var id: String { rawValue }
    }

    var body: some View {
        NavigationView {
            SourceCenterContent(onImport: { kind in importTarget = kind })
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

/// 站源内容（Sheet 与「我的 › 站源与模块」复用）
struct SourceCenterContent: View {
    @EnvironmentObject var model: AppModel
    var onImport: (SourceCenterSheet.ImportKind) -> Void

    struct GroupInfo {
        let origin: OriginType
        let icon: String
        let desc: String
        let importKind: SourceCenterSheet.ImportKind?
        let importTitle: String?
    }

    var groups: [GroupInfo] {
        [
            GroupInfo(origin: .fongmi, icon: "arrow.down.doc",
                      desc: "一份订阅包含多个站点（点播 / 直播 / 解析），导入后逐站标注引擎。",
                      importKind: .fongmi, importTitle: "导入订阅"),
            GroupInfo(origin: .guoapp, icon: "shippingbox",
                      desc: "单个站源模块（zip：manifest.json + main.js），在沙箱中运行。",
                      importKind: .guoapp, importTitle: "导入模块"),
            GroupInfo(origin: .bt, icon: "link",
                      desc: "磁力搜索模块（zip：manifest.json 声明式规则），产出磁力结果后走内置 BT 下载。",
                      importKind: .bt, importTitle: "导入模块"),
            GroupInfo(origin: .local, icon: "iphone",
                      desc: "本机能力：直接打开 magnet: 链接与 .torrent 文件，常驻不可卸载。",
                      importKind: nil, importTitle: nil),
        ]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if model.safeMode {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("安全模式", systemImage: "shield.lefthalf.filled")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.orange)
                        Text(model.safeModeNotice ?? "上次启动异常退出，未自动加载第三方模块。重新启用模块会先隔离预检。")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let crumb = model.lastCrashBreadcrumb {
                            Text("崩溃前最后一步：\(crumb.label)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 16) {
                            Button {
                                UIPasteboard.general.string = model.crashDiagnosticText()
                                model.showToast("诊断信息已复制")
                            } label: {
                                Text("复制诊断信息")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                        Button(role: .destructive) {
                            model.disableAllThirdPartyModules()
                        } label: {
                            Text("停用全部第三方模块")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
                    .cornerRadius(12)
                }
                if let recovery = model.sourceStore.recoveryNotice {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("站源数据恢复", systemImage: "externaldrive.badge.exclamationmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.orange)
                        Text(recovery)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
                    .cornerRadius(12)
                }
                ForEach(groups, id: \.origin) { group in
                    groupSection(group)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    func groupSection(_ group: GroupInfo) -> some View {
        let modules = model.sourceStore.all().filter { $0.origin == group.origin }
        let enabledCount = modules.filter { $0.enabled }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: group.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Theme.color(for: group.origin))
                    .frame(width: 34, height: 34)
                    .background(Theme.color(for: group.origin).opacity(0.15))
                    .cornerRadius(9)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(group.origin.label)
                            .font(.system(size: 15, weight: .semibold))
                        Text("已启用 \(enabledCount)/\(modules.count)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Text(group.desc)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let kind = group.importKind, let title = group.importTitle {
                    Button {
                        onImport(kind)
                    } label: {
                        Label(title, systemImage: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.color(for: group.origin).opacity(0.15))
                            .foregroundColor(Theme.color(for: group.origin))
                            .cornerRadius(9)
                    }
                    .buttonStyle(.plain)
                }
            }

            if modules.isEmpty {
                Text(group.importKind == nil ? "暂无" : "尚未导入，点右上角「\(group.importTitle ?? "导入")」添加")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
            } else {
                ForEach(modules) { module in
                    SourceModuleRow(
                        module: module,
                        isActive: module.id == model.activeModuleID,
                        isPreflighting: model.preflightingModuleID == module.id,
                        onToggle: { newValue in
                            // GuoApp 脚本模块启用先隔离预检，成功才落盘；
                            // 预检期间崩溃也不会形成崩溃循环（见 LaunchSafety）
                            if newValue {
                                model.enableModule(module)
                            } else {
                                model.disableModule(module)
                            }
                        },
                        onDomain: {
                            let count = model.sourceStore.module(id: module.id)?.hosts.count ?? 0
                            model.showToast("域名白名单共 \(count) 个（管理见「我的 › 权限与域名」）")
                        },
                        onDetect: { detect(module) }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // 已启用模块点行即设为当前源（首页立即切换）
                        if module.enabled && module.available
                            && (module.origin == .fongmi || module.origin == .guoapp) {
                            model.requestActivate(module)
                        }
                    }
                }
            }
        }
    }

    func detect(_ module: SourceModule) {
        switch module.engine {
        case .quickjsSandbox:
            model.showToast("预检：main.js 已就绪，QuickJS 沙箱可执行")
        case .nativeDeclared:
            model.showToast("预检：声明式模块，编译期解析器匹配")
        case .cloudBridge:
            model.showToast("预检：含 JAR 站点，需云桥或等价模块")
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
                            Image(systemName: "archivebox")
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
                    origin: .guoapp, kind: manifest.kind,
                    api: manifest.api, hosts: manifest.hosts, adult: manifest.adult,
                    enabled: false, available: true,
                    compatibilityBadge: "能力：\(caps.names.joined(separator: " / "))",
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

/// BT 磁力模块导入：与 GuoApp 模块一致的 zip 导入（manifest.json 声明式规则），
/// 也支持粘贴清单 JSON / 清单或 zip 的 URL。标准写法见 docs/module-format.md。
struct ImportBTView: View {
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
                    header(color: Theme.color(for: .bt),
                           title: "导入 BT 磁力模块",
                           desc: "与 GuoApp 模块相同的 zip 包：manifest.json 声明搜索规则（search.url / selectors），不执行脚本。仅支持用户自建/获授权站点；App 不内置任何公开磁力站或 Tracker。")

                    Button {
                        showZipImporter = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "archivebox")
                            Text(zipName.map { "已选择：\($0)（点击更换）" }
                                 ?? "上传 BT 模块 .zip 文件（自动解出 manifest.json）")
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.color(for: .bt).opacity(0.16))
                        .foregroundColor(Theme.color(for: .bt))
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Theme.color(for: .bt).opacity(0.5), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    fieldLabel("manifest.json 内容（或清单 / .zip 下载链接）")
                    CodeTextEditor($manifestText, height: 150, mono: true)

                    if let errorText {
                        Label(errorText, systemImage: "xmark.octagon")
                            .font(.system(size: 12)).foregroundColor(.red)
                    }
                    if let preview {
                        previewCard(preview)
                        if let rule = preview.btSearch {
                            Text("搜索入口：\(rule.url)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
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
                        Toggle("已确认该模块的域名白名单与搜索规则",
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
                                .background(reviewed ? Theme.color(for: .bt) : Color.secondary.opacity(0.3))
                                .foregroundColor(reviewed ? .white : .secondary)
                                .cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                        .disabled(!reviewed)
                    }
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

    func importZipFile(_ url: URL) {
        errorText = nil
        preview = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let archive = try ZipArchiveReader.extractBTModule(from: data)
            guard let manifestString = String(data: archive.manifest, encoding: .utf8) else {
                throw ZipArchiveError.corruptedEntry(archive.manifestPath)
            }
            manifestText = manifestString
            mainJSText = archive.mainJS.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            sourceURL = nil
            zipName = url.lastPathComponent
            precheck()
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? "zip 读取失败"
            errorText = "zip 导入失败：\(reason)"
        }
    }

    func precheck() {
        errorText = nil
        preview = nil
        reviewed = false
        Task { @MainActor in
            do {
                var body = manifestText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else {
                    errorText = "清单内容为空"
                    return
                }
                sourceURL = nil
                if ImportFetcher.isImportURL(body) {
                    let originalURL = body
                    let downloaded = try await ImportFetcher.loadData(
                        originalURL, maxBytes: ImportFetcher.zipMaxBytes)
                    if ZipArchiveReader.isZip(downloaded) {
                        let archive = try ZipArchiveReader.extractBTModule(from: downloaded)
                        guard let manifestString = String(data: archive.manifest, encoding: .utf8) else {
                            throw ZipArchiveError.corruptedEntry(archive.manifestPath)
                        }
                        manifestText = manifestString
                        mainJSText = archive.mainJS.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        body = manifestString.trimmingCharacters(in: .whitespacesAndNewlines)
                        zipName = URL(string: originalURL)?.lastPathComponent
                    } else {
                        body = String(data: downloaded, encoding: .utf8) ?? ""
                        manifestText = body
                        mainJSText = ""
                        sourceURL = originalURL
                    }
                }
                guard let data = body.data(using: .utf8), !body.isEmpty else {
                    errorText = "清单内容为空"
                    return
                }
                if !mainJSText.isEmpty {
                    errorText = "BT 模块只支持声明式 search 规则，不执行 main.js；请移除脚本后重新打包"
                    return
                }
                let manifest = try BtManifestParser.parse(data)
                preview = SourceModule(
                    id: manifest.id, name: manifest.name, version: manifest.version,
                    origin: .bt, kind: .bt,
                    hosts: manifest.hosts, adult: manifest.adult,
                    enabled: false, available: true,
                    compatibilityBadge: "BT-Module · 声明式规则",
                    engine: .nativeDeclared,
                    btSearch: manifest.search
                )
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "清单解析失败"
            }
        }
    }

    func install() {
        let result = model.importBT(
            manifestData: manifestText.data(using: .utf8) ?? Data(),
            mainJS: mainJSText.isEmpty ? nil : Data(mainJSText.utf8),
            updateURL: sourceURL)
        switch result {
        case .success(let module):
            model.showToast("已导入 BT 模块：\(module.name)")
            dismiss()
        case .failure(let error):
            errorText = (error as? LocalizedError)?.errorDescription ?? "导入失败"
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
