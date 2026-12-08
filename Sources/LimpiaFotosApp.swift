import SwiftUI

@main
struct LimpiaFotosApp: App {
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @StateObject private var library = PhotoLibraryService()
    @StateObject private var analyzer = DuplicateAnalyzerService()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(analyzer)
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
                .tint(.indigo)
        }
    }
}
