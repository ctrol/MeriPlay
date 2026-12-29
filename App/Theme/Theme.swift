import SwiftUI
import UIKit
import MeriCore

/// 品牌视觉（§4.3）与四类来源颜色。
enum Theme {
    static let brandGreen = Color(red: 0x8C/255, green: 0xC6/255, blue: 0x3F/255)
    static let brandYellow = Color(red: 0xE8/255, green: 0xD7/255, blue: 0x5B/255)
    static let ink = Color(red: 0x16/255, green: 0x1B/255, blue: 0x15/255)
    /// 页面背景：随浅/深色模式自适应。禁止写死深色——浅色模式下
    /// 语义文字是黑色，压在深色背景上不可读（2026-12-29 真机反馈）。
    static let pageBG = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0x0E/255, green: 0x12/255, blue: 0x0E/255, alpha: 1)
            : UIColor(red: 0xF4/255, green: 0xF6/255, blue: 0xF2/255, alpha: 1)
    })
    /// 卡片/胶囊背景：同上自适应
    static let cardBG = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0x1A/255, green: 0x20/255, blue: 0x1A/255, alpha: 1)
            : UIColor(red: 0xE6/255, green: 0xEB/255, blue: 0xE2/255, alpha: 1)
    })

    static var accent: Color { brandGreen }

    static func color(for origin: OriginType) -> Color {
        switch origin {
        case .fongmi: return Color(red: 0x3D/255, green: 0x7B/255, blue: 0xFF/255)
        case .guoapp: return Color(red: 0x8E/255, green: 0x6B/255, blue: 0xF0/255)
        case .bt: return Color(red: 0x2F/255, green: 0xB6/255, blue: 0xA9/255)
        case .local: return Color(red: 0x8A/255, green: 0x91/255, blue: 0x8E/255)
        }
    }
}

/// 来源徽章（S-04：身份始终可见）
struct OriginBadge: View {
    let origin: OriginType
    var compact = false

    var body: some View {
        Text(origin.label)
            .font(.system(size: compact ? 9 : 11, weight: .semibold))
            .foregroundColor(Theme.color(for: origin))
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 1.5 : 2.5)
            .background(Theme.color(for: origin).opacity(0.15))
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Theme.color(for: origin).opacity(0.5), lineWidth: 0.5)
            )
    }
}

/// 兼容性徽章（Vod-HTTP / JS-Module / 需云桥…）
struct CompatBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(6)
    }
}

/// 通用来源卡片：彩色左边框 + 徽章 + 启停开关
struct SourceModuleRow: View {
    let module: SourceModule
    var isActive: Bool = false
    /// 隔离预检中：开关禁用并显示进度，避免重复触发
    var isPreflighting: Bool = false
    let onToggle: (Bool) -> Void
    let onDomain: (() -> Void)?
    let onDetect: (() -> Void)?

    @State private var toggleWorking = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.color(for: module.origin))
                .frame(width: 4)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(module.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    OriginBadge(origin: module.origin, compact: true)
                    if isActive {
                        Text("当前")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.accent)
                            .cornerRadius(6)
                    }
                    Spacer()
                }
                HStack(spacing: 6) {
                    Text("v\(module.version) · \(module.origin.formatLabel)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    if let badge = module.compatibilityBadge {
                        CompatBadge(text: badge)
                    }
                }
                if !module.hosts.isEmpty {
                    Text("域名：\(module.hosts.prefix(2).joined(separator: ", "))\(module.hosts.count > 2 ? " 等 \(module.hosts.count) 个" : "")")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    if onDomain != nil {
                        Button {
                            onDomain?()
                        } label: {
                            Text("域名").font(.system(size: 12))
                        }
                    }
                    if onDetect != nil {
                        Button {
                            onDetect?()
                        } label: {
                            Text("检测").font(.system(size: 12))
                        }
                    }
                }
            }
            .padding(.vertical, 2)

            Spacer(minLength: 0)

            if isPreflighting {
                ProgressView()
                    .padding(.top, 4)
            }
            Toggle("", isOn: Binding(
                get: { module.enabled || (isPreflighting && toggleWorking) },
                set: { newValue in
                    guard module.available || !newValue else { return }
                    toggleWorking = newValue
                    // 延迟到下一轮 runloop 再触发启用：Toggle 的 set 发生在
                    // SwiftUI 视图更新期间，同步发布 @Published 状态
                    // （preflightingModuleID/toast）会重入视图更新，
                    // 是启用瞬间闪退的嫌疑面之一。
                    DispatchQueue.main.async {
                        onToggle(newValue)
                    }
                }
            ))
            .labelsHidden()
            .disabled(!module.available || isPreflighting)
            .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
            .meriOnChange(of: isPreflighting) { working in
                if !working { toggleWorking = false }
            }
            .meriOnChange(of: module.enabled) { _ in
                toggleWorking = false
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }
}
