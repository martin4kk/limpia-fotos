import SwiftUI

@main
struct LimpiaFotosApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @StateObject private var library = PhotoLibraryService.shared
    @StateObject private var analyzer = DuplicateAnalyzerService.shared
    @StateObject private var history = CleaningHistoryService.shared
    @StateObject private var certReminder = CertificateReminderService()
    @StateObject private var bgJobs = BackgroundJobService.shared

    init() {
        BackgroundJobService.registerBackgroundTasks()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(analyzer)
                .environmentObject(history)
                .environmentObject(certReminder)
                .environmentObject(bgJobs)
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
                .tint(.indigo)
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        bgJobs.triggerPilotOnLaunchIfNeeded()
                    case .background:
                        bgJobs.scheduleNextBackgroundAutoClean()
                    default:
                        break
                    }
                }
        }
    }
}
