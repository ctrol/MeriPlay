import SwiftUI
import MeriCore

/// 我的（U-08）：站源与模块 / 权限与域名 / 设置页群入口。
struct ProfileView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(LinearGradient(colors: [Theme.brandGreen, Theme.brandYellow],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 46, height: 46)
                            .overlay(Image(systemName: "person.fill").foregroundColor(.white))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("本地用户").font(.system(size: 16, weight: .semibold))
                            Text("签名到期提醒（D-03）：7 天免费签名，到期前 48h 提醒续签")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section("站源与模块") {
                    NavigationLink {
                        SourceCenterPage()
                    } label: {
                        Label("站源中心", systemImage: "square.stack.3d.up")
                    }
                    NavigationLink {
                        PermissionsView()
                    } label: {
                        Label("权限与域名", systemImage: "lock.shield")
                    }
                    NavigationLink {
                        CloudBridgeSettingsPage()
                    } label: {
                        HStack {
                            Label("云桥（自建服务）", systemImage: "server.rack")
                            Spacer()
                            Text(model.settings.cloudBridge != nil ? "已配置" : "未配置")
                                .font(.system(size: 12))
                                .foregroundColor(model.settings.cloudBridge != nil ? Theme.accent : .secondary)
                        }
                    }
                    NavigationLink {
                        ModuleCatalogPage()
                    } label: {
                        Label("模块目录与更新", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                }

                Section("诊断与调试") {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        HStack {
                            Label("诊断台", systemImage: "waveform.path.ecg")
                            Spacer()
                            Text("拦截 \(model.network.log.blockedCount())")
                                .font(.system(size: 12))
                                .foregroundColor(model.network.log.blockedCount() > 0 ? .orange : .secondary)
                        }
                    }
                }

                Section("设置") {
                    NavigationLink {
                        PlaybackSettingsPage()
                    } label: {
                        Label("播放与 BT 设置", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink {
                        AppearanceSettingsPage()
                    } label: {
                        Label("外观与隐私", systemImage: "circle.lefthalf.filled")
                    }
                    NavigationLink {
                        NetworkSettingsPage()
                    } label: {
                        Label("网络与解析", systemImage: "network")
                    }
                    NavigationLink {
                        AboutPage()
                    } label: {
                        Label("关于与使用条款", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("我的")
        }
    }
}

/// 站源中心列表页（与 Sheet 复用同一内容视图）
struct SourceCenterPage: View {
    @EnvironmentObject var model: AppModel
    @State private var kindSegment = 0
    @State private var originFilter: OriginType?
    @State private var enabledFilter = 0
    @State private var importTarget: SourceCenterSheet.ImportKind?

    var body: some View {
        SourceCenterContent(
            kindSegment: $kindSegment,
            originFilter: $originFilter,
            enabledFilter: $enabledFilter,
            onImport: { kind in importTarget = kind }
        )
        .environmentObject(model)
        .navigationTitle("站源与模块")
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

// MARK: - 设置页群（U-08，全部条目即时生效）

struct PlaybackSettingsPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("解码引擎（P-11）") {
                ForEach(EnginePreference.allCases, id: \.rawValue) { pref in
                    Button {
                        model.settings.enginePreference = pref
                        model.showToast("解码引擎：\(pref.label)")
                    } label: {
                        HStack {
                            Text(pref.label).font(.system(size: 14))
                            Spacer()
                            if model.settings.enginePreference == pref {
                                Image(systemName: "checkmark").foregroundColor(Theme.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                Text("自动：HLS/MP4/MOV → AVPlayer；MKV/AVI/TS/FLV/RTMP → MobileVLCKit（P1）；失败自动降级且继承进度")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Section("BT / 磁力（§2.8）") {
                Toggle("仅授权内容确认（合规必选）", isOn: Binding(
                    get: { model.settings.btAllowed },
                    set: { model.settings.btAllowed = $0; model.showToast($0 ? "已确认：仅用于合法授权内容" : "已关闭 BT 传输") }
                ))
                .tint(Theme.accent)
                Toggle("DHT 发现节点", isOn: Binding(
                    get: { model.settings.dhtEnabled },
                    set: { model.settings.dhtEnabled = $0; model.showToast($0 ? "DHT 已开启" : "DHT 已关闭") }
                ))
                .tint(Theme.accent)
                Stepper("上传限速：\(model.settings.uploadLimitKBps) KB/s", value: Binding(
                    get: { model.settings.uploadLimitKBps },
                    set: { model.settings.uploadLimitKBps = max(16, $0) }
                ), in: 16...8192, step: 64)
                .font(.system(size: 14))
            }
        }
        .navigationTitle("播放与 BT 设置")
    }
}

struct AppearanceSettingsPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("外观（U-07）") {
                Toggle("深色模式", isOn: Binding(
                    get: { model.settings.darkMode },
                    set: { model.settings.darkMode = $0 }
                ))
                .tint(Theme.accent)
            }
            Section("隐私") {
                Toggle("封面模糊", isOn: Binding(
                    get: { model.settings.coverBlur },
                    set: { model.settings.coverBlur = $0; model.showToast($0 ? "封面已模糊" : "封面已清晰") }
                ))
                .tint(Theme.accent)
                Toggle("无痕模式（不写历史/追剧）", isOn: Binding(
                    get: { model.settings.incognito },
                    set: { model.settings.incognito = $0; model.showToast($0 ? "无痕开启：顶部将出现标识" : "无痕关闭") }
                ))
                .tint(Theme.accent)
            }
            Section {
                Button {
                    if let url = URL(string: "https://www.apple.com/legal/privacy/") { /* 占位 */ _ = url }
                    model.showToast("条款已重看（D-05：可随时查看）")
                } label: {
                    Text("重看使用条款").font(.system(size: 14)).foregroundColor(Theme.accent)
                }
            }
        }
        .navigationTitle("外观与隐私")
    }
}

struct NetworkSettingsPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("网络（S-06）") {
                Text("DoH / 代理 / 请求头注入：随 FongMi 订阅的 doh / proxy / headers 字段生效")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            Section("拦截统计（S-11 诊断）") {
                HStack {
                    Text("白名单外拦截次数")
                    Spacer()
                    Text("\(model.network.log.blockedCount())")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.orange)
                }
                Text("日志已脱敏：仅记录域名与动作，不含查询串")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("网络与解析")
    }
}

struct AboutPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("版本") {
                LabeledRow(label: "App", value: "MeriPlay 美梨")
                LabeledRow(label: "版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                LabeledRow(label: "构建", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
                LabeledRow(label: "分发", value: "GitHub Actions · 未签名 IPA")
            }
            Section("侧载自检（D-04）") {
                LabeledRow(label: "Bundle ID", value: Bundle.main.bundleIdentifier ?? "com.meriplay.ios")
                LabeledRow(label: "更新源", value: "altstore.json（Release/Pages）")
                LabeledRow(label: "签名到期", value: "7 天（由签名工具记录）")
            }
            Section("开源许可") {
                Text("QuickJS-NG（MIT）· libtorrent + Boost（BSD）· MobileVLCKit（LGPLv2.1，P1 接入）")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("未打包 GPL 的 drpy2 运行时本体；drpy 规则由自研兼容层解释执行")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Section {
                Button {
                    model.showSourceCenter = true
                } label: {
                    Text("打开站源中心").font(.system(size: 14)).foregroundColor(Theme.accent)
                }
            }
        }
        .navigationTitle("关于与使用条款")
    }
}

struct LabeledRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(.system(size: 14))
            Spacer()
            Text(value)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

/// 云桥配置（S-08 / M2-5）：JAR 站点由用户自部署服务端运行，
/// App 仅按 CatVod Result 契约消费 HTTP JSON；不托管不分发任何云桥服务。
struct CloudBridgeSettingsPage: View {
    @EnvironmentObject var model: AppModel
    @State private var serverURL = ""
    @State private var token = ""
    @State private var testing = false
    @State private var testResult: String?

    var body: some View {
        List {
            Section {
                TextField("https://your-server.example.com", text: $serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                TextField("访问令牌（可选）", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            } header: {
                Text("云桥服务端")
            } footer: {
                Text("仅支持 HTTPS；局域网调试允许 http://127.0.0.1、192.168.* 等私网地址。MeriPlay 不提供云桥服务端，请自行部署并遵守站点内容版权要求。")
            }

            Section {
                Button {
                    saveAndTest()
                } label: {
                    HStack {
                        if testing { ProgressView().padding(.trailing, 6) }
                        Text(testing ? "测试连接中…" : "保存并测试连接")
                    }
                }
                .disabled(testing || serverURL.isEmpty)
                if let testResult {
                    Text(testResult)
                        .font(.system(size: 12))
                        .foregroundColor(testResult.hasPrefix("连接成功") ? Theme.accent : .red)
                }
            } header: {
                Text("测试")
            }

            Section {
                LabeledRow(label: "协议", value: "MeriPlay 云桥 v1")
                LabeledRow(label: "端点", value: "/v1/ping · /v1/site/{key}/home·category·detail·search·player")
                LabeledRow(label: "鉴权", value: token.isEmpty ? "无（可空）" : "Bearer Token")
            } header: {
                Text("契约说明")
            }
        }
        .navigationTitle("云桥")
        .onAppear {
            if let config = model.settings.cloudBridge {
                serverURL = config.serverURL
                token = config.token
            }
        }
    }

    func saveAndTest() {
        let config = CloudBridgeConfig(
            serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        model.settings.cloudBridge = config
        testing = true
        testResult = nil
        Task { @MainActor in
            defer { testing = false }
            do {
                // 用临时引擎对自建服务执行 /v1/ping 健康检查
                let site = FongMiSite(key: "ping", name: "ping", type: 3,
                                      api: "csp_ping", engine: .needCloudBridge, enabled: true)
                let engine = CloudBridgeEngine(site: site, moduleID: "bridge.ping",
                                               config: config, network: model.network)
                try await engine.ping()
                testResult = "连接成功：云桥可用，JAR 站点（csp_*）已解锁"
                model.showToast("云桥连接成功")
            } catch {
                testResult = "连接失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")"
            }
        }
    }
}
