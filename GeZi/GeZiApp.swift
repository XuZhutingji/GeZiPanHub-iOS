import SwiftUI

@main
struct GeZiApp: App {
    @StateObject private var center = DownloadCenter.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(center)
                .tint(Theme.brand)
        }
    }
}
