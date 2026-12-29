import SwiftUI

@main
struct LimpiaFotosApp: App {
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @StateObject private var library = PhotoLibraryService()
    @StateObject private var analyzer = DuplicateAnalyzerService()
    @StateObject private var history = CleaningHistoryService()
    @StateObject private var certReminder = CertificateReminderService()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(analyzer)
                .environmentObject(history)
                .environmentObject(certReminder)
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
                .tint(.indigo)
        }
    }
}
