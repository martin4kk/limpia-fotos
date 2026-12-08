import SwiftUI

@main
struct LimpiaFotosApp: App {
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @StateObject private var library = PhotoLibraryService()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
                .tint(.indigo)
        }
    }
}
