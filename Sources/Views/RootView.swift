import SwiftUI

enum AppTab: Hashable {
    case home, screenshots, swipe, settings
}

struct RootView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(go: { tab = $0 })
                .tabItem { Label("Inicio", systemImage: "sparkles") }
                .tag(AppTab.home)

            ScreenshotsView()
                .tabItem { Label("Capturas", systemImage: "camera.viewfinder") }
                .tag(AppTab.screenshots)

            SwipeReviewView()
                .tabItem { Label("Swipe", systemImage: "hand.draw") }
                .tag(AppTab.swipe)

            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .task { library.refreshCounts() }
    }
}
