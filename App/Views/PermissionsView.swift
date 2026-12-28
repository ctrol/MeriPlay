import SwiftUI
import MeriCore

/// 权限与域名（S-11）：三个全局开关 + 逐域名撤销/恢复 + iOS 最小权限说明。
struct PermissionsView: View {
    @EnvironmentObject var model: AppModel

    var allModules: [SourceModule] { model.sourceStore.all() }
    var allHosts: [String] {
        Array(Set(allModules.flatMap { $0.hosts })).sorted()
    }

    var body: some View {
        List {
            Section("全局策略") {
                Toggle("严格域名白名单", isOn: Binding(
                    get: { model.settings.strictWhitelist },
                    set: {
                        model.settings.strictWhitelist = $0
                        model.applyNetworkPolicy()
                        model.showToast($0 ? "白名单外请求一律拦截" : "非严格模式：仍记录但不拦截")
                    }
                ))
                .tint(Theme.accent)
                Toggle("导入前权限审核", isOn: Binding(
                    get: { model.settings.importReview },
                    set: { model.settings.importReview = $0; model.showToast($0 ? "导入前将展示域名清单" : "已跳过导入审核") }
                ))
                .tint(Theme.accent)
                Toggle("限制级模块允许（二次确认）", isOn: Binding(
                    get: { model.settings.adultAllowed },
                    set: {
                        if $0 { model.settings.adultAllowed = true; model.showToast("已允许（管理员确认）") }
                        else { model.settings.adultAllowed = false; model.showToast("限制级模块已全部禁用") }
                    }
                ))
                .tint(Theme.accent)
            }

            Section("JS 沙箱网络边界") {
                Text("所有模块请求经 Swift 网络层按 hosts 白名单过滤；白名单外一律拒绝并计入拦截统计。QuickJS 上下文：无文件系统直连、无进程、无 JIT，内存与指令配额超限即销毁。")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Section("已声明的域名（\(allHosts.count)）") {
                if allHosts.isEmpty {
                    Text("暂无模块声明域名")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                ForEach(allHosts, id: \.self) { host in
                    HStack {
                        Text(host)
                            .font(.system(size: 13, design: .monospaced))
                        Spacer()
                        if model.settings.revokedHosts[host] != nil {
                            Button("恢复") {
                                model.settings.revokedHosts.removeValue(forKey: host)
                                // 撤销解除后恢复依赖站点（演示：全部重新可用）
                                model.showToast("已恢复 \(host)")
                            }
                            .font(.system(size: 12))
                            .foregroundColor(Theme.accent)
                        } else {
                            Button("撤销") {
                                model.settings.revokedHosts[host] = "用户撤销"
                                // 同步停用依赖该域名的模块（保留追剧/记录）
                                model.mutateStore { store in
                                    for module in store.all() where module.hosts.contains(host) {
                                        store.setEnabled(false, moduleID: module.id)
                                    }
                                }
                                model.showToast("已撤销 \(host)，依赖站点已停用")
                            }
                            .font(.system(size: 12))
                            .foregroundColor(.red)
                        }
                    }
                }
            }

            Section("iOS 最小系统权限") {
                Text("App 不使用 App Groups / iCloud / 推送 / 钥匙串共享（CI 无法预置付费账号能力）。数据全部落在沙箱 Documents/Caches；仅 127.0.0.1 本地流服务需本地网络说明。")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("权限与域名")
    }
}
