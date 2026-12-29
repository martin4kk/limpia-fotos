import SwiftUI

enum AppTab: Hashable {
    case home, duplicates, videos, swipe, settings
}

struct RootView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(go: { tab = $0 })
                .tabItem { Label("Espacio", systemImage: "sparkles") }
                .tag(AppTab.home)

            DuplicatesView()
                .tabItem { Label("IA Limpieza", systemImage: "square.on.square") }
                .tag(AppTab.duplicates)

            VideosView()
                .tabItem { Label("Videos", systemImage: "film.stack") }
                .tag(AppTab.videos)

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
