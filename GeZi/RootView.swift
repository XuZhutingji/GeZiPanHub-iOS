import SwiftUI

struct RootView: View {
    @EnvironmentObject private var center: DownloadCenter
    @ObservedObject private var inbox = ParseInbox.shared
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(0)

            ParseView()
                .tabItem { Label("解析", systemImage: "link") }
                .tag(1)

            DownloadsView()
                .tabItem { Label("下载", systemImage: "arrow.down.circle") }
                .tag(2)

            LibraryView()
                .tabItem { Label("文件", systemImage: "folder") }
                .tag(3)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(4)
        }
        .onChange(of: inbox.nonce) { _ in
            // 搜索页点了夸克/UC 结果：切到解析页，ParseView 会取走链接自动解析
            tab = 1
        }
    }
}
