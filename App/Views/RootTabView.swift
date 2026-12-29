import SwiftUI
import UIKit

/// 6 项主导航（§4.1）。站源中心以 Sheet 挂载，各页共享。
///
/// iOS 原生 `TabView` 在 iPhone 上最多显示 5 项，超出部分会被系统自动折叠进「更多」，
/// 导致「记录」「我的」需要二次点击。这里改用自定义等宽底栏，让 6 个入口一次全部可见。
struct RootTabView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DiscoverView()
                    .opacity(tab == 0 ? 1 : 0)
                    .allowsHitTesting(tab == 0)
                    .accessibilityHidden(tab != 0)
                SearchView()
                    .opacity(tab == 1 ? 1 : 0)
                    .allowsHitTesting(tab == 1)
                    .accessibilityHidden(tab != 1)
                LiveView()
                    .opacity(tab == 2 ? 1 : 0)
                    .allowsHitTesting(tab == 2)
                    .accessibilityHidden(tab != 2)
                FollowView()
                    .opacity(tab == 3 ? 1 : 0)
                    .allowsHitTesting(tab == 3)
                    .accessibilityHidden(tab != 3)
                LibraryView()
                    .opacity(tab == 4 ? 1 : 0)
                    .allowsHitTesting(tab == 4)
                    .accessibilityHidden(tab != 4)
                ProfileView()
                    .opacity(tab == 5 ? 1 : 0)
                    .allowsHitTesting(tab == 5)
                    .accessibilityHidden(tab != 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            MeriBottomBar(selection: $tab)
        }
        .ignoresSafeArea(edges: .bottom)
        .sheet(isPresented: $model.showSourceCenter) {
            SourceCenterSheet()
                .environmentObject(model)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.82))
                    .foregroundColor(.white)
                    .cornerRadius(20)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
    }
}

/// 6 项等宽底栏，自动适配 Home Indicator 安全区。
private struct MeriBottomBar: View {
    @Binding var selection: Int
    @Environment(\.colorScheme) private var colorScheme

    private let items: [(title: String, icon: String)] = [
        ("发现", "square.grid.2x2"),
        ("搜索", "magnifyingglass"),
        ("直播", "tv"),
        ("追剧", "heart"),
        ("记录", "clock.arrow.circlepath"),
        ("我的", "person")
    ]

    private var bottomInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets.bottom ?? 0
    }

    /// 浅色底栏需更深的选择色以保证对比度；深色底栏沿用品牌绿。
    private var selectedTint: Color {
        colorScheme == .dark
            ? Theme.accent
            : Color(red: 0x3F / 255, green: 0x6E / 255, blue: 0x18 / 255)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)

            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button {
                        selection = index
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon)
                                .font(.system(size: 20, weight: selection == index ? .semibold : .regular))
                                .frame(height: 24)
                            Text(item.title)
                                .font(.system(size: 10, weight: selection == index ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(selection == index ? selectedTint : Color(.secondaryLabel))
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(selection == index ? [.isSelected] : [])
                }
            }

            // Home Indicator 区域沿用底栏背景，不压缩 6 个菜单项的可点区域
            Color.clear.frame(height: bottomInset)
        }
        // 语义背景随系统浅/深色模式自适应，避免「深色底栏 + 深色文字」导致菜单不可读
        .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .bottom))
    }
}
