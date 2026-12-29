import AppIntents
import Foundation

struct RunAutoCleanIntent: AppIntent {
    static var title: LocalizedStringResource = "Ejecutar Limpieza Automática"
    static var description = IntentDescription(
        "Comprime videos y fotos pesadas, convierte Live Photos en segundo plano y prepara duplicados y capturas viejas para liberar espacio."
    )
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let summary = await BackgroundJobService.shared.runHeadlessAutoClean()
        return .result(dialog: "\(summary)")
    }
}

struct LimpiaFotosShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunAutoCleanIntent(),
            phrases: [
                "Limpiar fotos automáticamente con \(.applicationName)",
                "Ejecutar piloto automático en \(.applicationName)"
            ],
            shortTitle: "Limpieza Automática",
            systemImageName: "sparkles"
        )
    }
}
