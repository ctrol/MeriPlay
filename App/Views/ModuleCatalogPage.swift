import SwiftUI
import MeriCore

/// 模块在线目录与签名更新（S-09 / M5-1）：用户自配置目录地址，逐条目 SHA-256 校验后安装。
struct ModuleCatalogPage: View {
    @EnvironmentObject var model: AppModel
    @State private var catalogURL = ""
    @State private var candidates: [UpdateCandidate] = []
    @State private var loading = false
    @State private var installingID: String?
    @State private var errorText: String?
    @State private var checked = false

    var body: some View {
        List {
            Section {
                TextField("https://your-server.example.com/catalog.json", text: $catalogURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    model.settings.catalogURL = catalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    checkUpdates()
                } label: {
                    HStack {
                        if loading { ProgressView().padding(.trailing, 6) }
                        Text(loading ? "检查中…" : "保存地址并检查更新")
                            .foregroundColor(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(loading || catalogURL.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("目录地址（用户自建）")
            } footer: {
                Text("MeriPlay 不内置或托管任何公共模块目录。目录 JSON 格式：{\"modules\":[{\"id\",\"name\",\"version\",\"url\",\"sha256\"?, \"mainJS\"?, \"mainJSSHA256\"?, \"kind\"?, \"hosts\"?}]}。仅允许 HTTPS 或局域网私网 HTTP。")
            }

            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12)).foregroundColor(.red)
                }
            }

            if checked && candidates.isEmpty && errorText == nil {
                Section {
                    Text("目录中没有模块条目").font(.system(size: 12)).foregroundColor(.secondary)
                }
            }

            if !candidates.isEmpty {
                Section("目录模块（\(candidates.count)）") {
                    ForEach(candidates) { candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(candidate.entry.name).font(.system(size: 14, weight: .semibold))
                                Spacer()
                                if let installed = candidate.installedVersion {
                                    Text("\(installed) → \(candidate.entry.version)")
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                } else {
                                    Text("v\(candidate.entry.version) · 新模块")
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                            if let sha = candidate.entry.sha256 {
                                Text("SHA-256 \(sha.prefix(16))…")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            HStack {
                                if candidate.isUpdate {
                                    Button {
                                        install(candidate.entry)
                                    } label: {
                                        Label(installingID == candidate.entry.id ? "安装中…" :
                                                (candidate.installedVersion == nil ? "安装" : "更新"),
                                              systemImage: "arrow.down.circle")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(Theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(installingID != nil)
                                } else {
                                    Text("已是最新").font(.system(size: 11)).foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section("安全说明") {
                Text("安装前核对目录条目中的 SHA-256 指纹；指纹不匹配将拒绝写入。已有模块的启用状态在更新后自动保留，观看记录与追剧不受影响。")
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
        }
        .navigationTitle("模块目录与更新")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if catalogURL.isEmpty { catalogURL = model.settings.catalogURL ?? "" }
        }
    }

    func checkUpdates() {
        errorText = nil
        checked = true
        guard let urlString = model.settings.catalogURL, !urlString.isEmpty,
              let url = URL(string: urlString) else {
            errorText = CatalogError.noCatalogURL.errorDescription
            return
        }
        loading = true
        Task { @MainActor in
            defer { loading = false }
            do {
                let service = ModuleUpdateChecker(network: model.network, installer: model.installer)
                let catalog = try await service.fetchCatalog(url: url)
                candidates = service.candidates(catalog: catalog, installed: model.sourceStore.all())
            } catch {
                candidates = []
                errorText = (error as? LocalizedError)?.errorDescription ?? "目录检查失败"
            }
        }
    }

    func install(_ entry: CatalogEntry) {
        installingID = entry.id
        errorText = nil
        Task { @MainActor in
            defer { installingID = nil }
            do {
                let service = ModuleUpdateChecker(network: model.network, installer: model.installer)
                let module = try await service.install(entry: entry)
                model.mutateStore { $0.upsert(module) }
                if let index = candidates.firstIndex(where: { $0.entry.id == entry.id }) {
                    candidates[index] = UpdateCandidate(
                        entry: entry, installedVersion: module.version, isUpdate: false)
                }
                model.showToast("已安装：\(module.name) v\(module.version)")
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "安装失败"
            }
        }
    }
}
