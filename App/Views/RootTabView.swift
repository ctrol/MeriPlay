import SwiftUI

/// 5 Tab 主导航（§4.1）。站源中心以 Sheet 挂载，各页共享。
struct RootTabView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DiscoverView()
                .tabItem { Label("发现", systemImage: "square.grid.2x2") }
                .tag(0)
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(1)
            LiveView()
                .tabItem { Label("直播", systemImage: "tv") }
                .tag(2)
            FollowView()
                .tabItem { Label("追剧", systemImage: "heart") }
                .tag(3)
            LibraryView()
                .tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }
                .tag(4)
            ProfileView()
                .tabItem { Label("我的", systemImage: "person") }
                .tag(5)
        }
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
