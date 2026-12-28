import SwiftUI
import MeriCore

/// 直播页（L-01，P1）：分组侧栏 + 频道列表；M1 展示已启用直播源的频道解析结果占位。
struct LiveView: View {
    @EnvironmentObject var model: AppModel
    @State private var groups: [LiveGroup] = []
    @State private var selectedGroup = 0
    @State private var selectedChannel: Channel?

    var body: some View {
        NavigationView {
            if groups.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                Button {
                                    selectedGroup = index
                                } label: {
                                    Text(group.name)
                                        .font(.system(size: 13, weight: selectedGroup == index ? .semibold : .regular))
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity)
                                        .background(selectedGroup == index ? Theme.accent.opacity(0.15) : Color.clear)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(width: 96)

                    List(groups[selectedGroup].channels) { channel in
                        Button {
                            selectedChannel = channel
                        } label: {
                            HStack {
                                Text(channel.name).font(.system(size: 14))
                                Spacer()
                                if channel.urls.count > 1 {
                                    Text("\(channel.urls.count) 线路")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
                .navigationTitle("直播")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear(perform: reload)
        .meriOnChange(of: model.activeModuleID) { _ in reload() }
        .meriOnChange(of: model.storeRevision) { _ in reload() }
    }

    @ViewBuilder
    var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tv")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("暂无直播源")
                .font(.system(size: 15, weight: .semibold))
            Text("在站源中心导入含 lives 配置的 FongMi 订阅或 M3U / TXT 源")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.showSourceCenter = true
            } label: {
                Text("打开站源中心")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.accent)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("直播")
    }

    func reload() {
        // M1：展示解析器能力占位；真实频道列表由 M2 网络拉取 + LiveTextParser 解析
        groups = []
    }
}

/// 追剧页（U-01）：跨源统一 ID，按源筛选；M1 为记录占位。
struct FollowView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter = 0

    var filters: [String] { ["有更新", "全部追剧"] }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(Array(filters.enumerated()), id: \.offset) { index, name in
                        Button {
                            filter = index
                        } label: {
                            Text(name)
                                .font(.system(size: 13, weight: filter == index ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(filter == index ? Theme.accent.opacity(0.2) : Color(.secondarySystemGroupedBackground))
                                .foregroundColor(filter == index ? Theme.accent : .secondary)
                                .cornerRadius(14)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(14)

                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "heart")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("还没有追剧")
                        .font(.system(size: 15, weight: .semibold))
                    Text("追剧按统一 ID <源ID>::<条目ID> 保存，切换站源不丢失")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer()
            }
            .navigationTitle("追剧")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
