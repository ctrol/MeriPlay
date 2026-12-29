import SwiftUI
import MeriCore

/// 诊断台 / 调试台（S-10 / S-11，M5-2）：引擎状态、白名单拦截日志与脱敏报告导出。
struct DiagnosticsView: View {
    @EnvironmentObject var model: AppModel
    @State private var entries: [InterceptionLog.Entry] = []
    @State private var shareReport: ShareURL?
    @State private var dhtNodes = 0

    var body: some View {
        List {
            Section("引擎与能力状态") {
                LabeledRow(label: "QuickJS 沙箱", value: "CQuickJS v0.19.0 · 已静态链接")
                LabeledRow(label: "libtorrent", value: model.btEngineDegraded ? "降级占位（初始化失败）" : "v2.0.16 · 运行中")
                if let initError = model.btEngineInitError {
                    LabeledRow(label: "BT 初始化错误", value: initError)
                }
                LabeledRow(label: "DHT 路由节点", value: model.btEngineDegraded ? "不可用" : "\(dhtNodes) 个")
                LabeledRow(label: "本地流服务", value: model.streamServer != nil ? "127.0.0.1 Range 就绪" : "不可用")
                LabeledRow(label: "MobileVLCKit", value: vlcStatus)
                LabeledRow(label: "云桥", value: model.settings.cloudBridge == nil ? "未配置" : "已配置")
                LabeledRow(label: "白名单策略", value: model.settings.strictWhitelist ? "严格拦截" : "仅记录")
            }

            Section("网络请求统计（脱敏，仅域名）") {
                HStack {
                    Text("总记录 / 放行 / 拦截")
                    Spacer()
                    Text("\(entries.count) / \(model.network.log.allowedCount()) / \(model.network.log.blockedCount())")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(model.network.log.blockedCount() > 0 ? .orange : .primary)
                }
                Text("日志 FIFO 上限 500 条，不记录 URL 查询串与请求体。")
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }

            Section("拦截与放行日志") {
                if entries.isEmpty {
                    Text("暂无网络请求记录").font(.system(size: 12)).foregroundColor(.secondary)
                }
                ForEach(entries.reversed()) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: entry.allowed ? "checkmark.circle" : "xmark.octagon")
                            .font(.system(size: 12))
                            .foregroundColor(entry.allowed ? Theme.accent : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.host)
                                .font(.system(size: 12, design: .monospaced))
                            if let reason = entry.reason {
                                Text(reason).font(.system(size: 11)).foregroundColor(.orange)
                            }
                        }
                        Spacer()
                        Text(timeString(entry.date))
                            .font(.system(size: 10)).foregroundColor(.secondary)
                    }
                }
            }

            Section {
                Button {
                    exportReport()
                } label: {
                    Label("导出脱敏诊断报告", systemImage: "square.and.arrow.up")
                        .font(.system(size: 14)).foregroundColor(Theme.accent)
                }
                .buttonStyle(.plain)
                Button {
                    model.network.log.clear()
                    entries = []
                } label: {
                    Label("清空日志", systemImage: "trash")
                        .font(.system(size: 14)).foregroundColor(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("诊断台")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            entries = model.network.log.snapshot()
            dhtNodes = (model.btEngine as? LibtorrentEngine)?.dhtNodeCount() ?? 0
        }
        .sheet(item: $shareReport) { target in
            ShareSheet(items: [target.url])
        }
    }

    var vlcStatus: String {
        Bundle.main.url(forResource: "MobileVLCKit", withExtension: "framework",
                        subdirectory: "Frameworks") != nil
            ? "动态框架已嵌入" : "未嵌入"
    }

    func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    func exportReport() {
        let lines = [
            "MeriPlay 诊断报告（脱敏）",
            "导出时间：\(Date())",
            "严格白名单：\(model.settings.strictWhitelist)",
            "BT 引擎：\(model.btEngineDegraded ? "降级" : "运行中")",
            "DHT 路由节点：\(dhtNodes)",
            "BT 初始化错误：\(model.btEngineInitError ?? "无")",
            "云桥：\(model.settings.cloudBridge == nil ? "未配置" : "已配置")",
            "已安装模块：\(model.sourceStore.all().count)",
            "观看记录：\(model.playbackStore.allHistory().count)",
            "追剧：\(model.playbackStore.allFollows().count)",
            "离线导出：\(model.downloadManager.items.count)",
            "--- 请求日志（仅域名/动作）---"
        ] + entries.reversed().map { entry in
            "\(timeString(entry.date)) \(entry.allowed ? "ALLOW" : "BLOCK") \(entry.host) \(entry.reason ?? "")"
        }
        let text = lines.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meriplay-diagnostics.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        shareReport = ShareURL(url: url)
    }
}
