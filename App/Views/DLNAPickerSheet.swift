import SwiftUI
import MeriCore

/// 局域网 DLNA 投播面板（P2 / M5-2）：SSDP 发现 → 选择私网渲染设备 → AVTransport 起播。
struct DLNAPickerSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let source: MediaSource
    @State private var devices: [DLNADevice] = []
    @State private var scanning = false
    @State private var castTarget: DLNADevice?
    @State private var errorText: String?

    var body: some View {
        NavigationView {
            List {
                Section {
                    Button {
                        scan()
                    } label: {
                        HStack {
                            if scanning { ProgressView().padding(.trailing, 6) }
                            Text(scanning ? "正在扫描局域网设备…" : "重新扫描设备")
                                .foregroundColor(Theme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(scanning)
                    Text("仅发现并控制 127.0.0.1 / 10.* / 192.168.* / 172.16–31.* / *.local 局域网设备；App 不连接任何公共投播服务。")
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12)).foregroundColor(.red)
                    }
                }
                Section("可用设备（\(devices.count)）") {
                    if devices.isEmpty && !scanning {
                        Text("未发现支持 AVTransport 的 DLNA 渲染设备")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    ForEach(devices) { device in
                        Button {
                            cast(device)
                        } label: {
                            HStack {
                                Image(systemName: "tv.and.mediabox")
                                    .foregroundColor(castTarget?.id == device.id ? Theme.accent : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name).font(.system(size: 14))
                                    Text(device.controlURL.host ?? "")
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                }
                                Spacer()
                                if castTarget?.id == device.id {
                                    Image(systemName: "checkmark").foregroundColor(Theme.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if castTarget != nil {
                    Section {
                        Button {
                            stopCast()
                        } label: {
                            Text("停止投播").font(.system(size: 14)).foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("DLNA 投播")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear(perform: scan)
    }

    func scan() {
        scanning = true
        errorText = nil
        Task { @MainActor in
            defer { scanning = false }
            let discoverer = DLNADiscoverer()
            devices = await discoverer.discover(timeout: 2.0)
            if devices.isEmpty { errorText = DLNAError.noDevices.errorDescription }
        }
    }

    func cast(_ device: DLNADevice) {
        errorText = nil
        Task { @MainActor in
            do {
                let controller = DLNAController()
                try await controller.setAVTransportURI(device: device, url: source.url, title: source.title)
                try await controller.play(device: device)
                castTarget = device
                model.showToast("已投播到：\(device.name)")
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "投播失败"
            }
        }
    }

    func stopCast() {
        guard let device = castTarget else { return }
        Task { @MainActor in
            do {
                try await DLNAController().stop(device: device)
                castTarget = nil
                model.showToast("已停止 DLNA 投播")
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? "停止失败"
            }
        }
    }
}
