import SwiftUI

/// MeriPlay 入口（D-05：未同意条款不得进入主界面）。
@main
struct MeriPlayApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            if model.termsAccepted {
                RootTabView()
                    .environmentObject(model)
                    .preferredColorScheme(model.settings.darkMode ? .dark : .light)
            } else {
                TermsView()
                    .environmentObject(model)
                    .preferredColorScheme(model.settings.darkMode ? .dark : .light)
            }
        }
    }
}

/// 首次启动条款与版权免责（D-05）
struct TermsView: View {
    @EnvironmentObject var model: AppModel
    @State private var agreed = false
    @State private var showWarning = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 8) {
                        Circle()
                            .fill(LinearGradient(colors: [Theme.brandGreen, Theme.brandYellow],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 72, height: 72)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 26))
                                    .foregroundColor(.white)
                                    .offset(x: 2)
                            )
                        Text("MeriPlay · 美梨")
                            .font(.system(size: 24, weight: .bold))
                        Text("面向个人使用的媒体播放器（侧载版）")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)

                    termsCard(title: "服务性质", body: "MeriPlay 本身不提供、不内置、不存储任何影视内容、站源代码、Tracker 列表或磁力索引；所有播放能力均来自您自行导入的合法授权来源。")
                    termsCard(title: "内容合规", body: "您应仅导入有权访问的内容来源；对未经授权传播的版权内容，请在观看后 24 小时内自行删除。App 不破解 VIP、不解密版权保护流。")
                    termsCard(title: "iOS 侧载边界", body: "本 App 通过 AltStore/SideStore 等工具侧载安装，免费签名 7 天过期，需定期续签；App 不请求、不存储任何 Apple 账号信息。")
                    termsCard(title: "隐私", body: "所有数据仅存储在您的设备本地；日志默认脱敏，不包含搜索词与观看记录；App 不采集任何个人数据。")

                    Button {
                        agreed.toggle()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: agreed ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundColor(agreed ? Theme.accent : .secondary)
                            Text("我已阅读并同意以上条款")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.primary)
                            Spacer()
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                    }
                    .buttonStyle(.plain)

                    Button {
                        if agreed {
                            model.acceptTerms()
                        } else {
                            showWarning = true
                        }
                    } label: {
                        Text("进入 MeriPlay")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(agreed ? Theme.accent : Color.secondary.opacity(0.3))
                            .foregroundColor(agreed ? .white : .secondary)
                            .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("使用条款")
            .navigationBarTitleDisplayMode(.inline)
            .alert("请先勾选同意", isPresented: $showWarning) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("未同意使用条款无法进入主界面。")
            }
        }
    }

    func termsCard(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            Text(body)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }
}
