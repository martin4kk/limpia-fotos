import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @AppStorage("screenshotAgeDays") private var ageRaw = ScreenshotAge.months6.rawValue
    @AppStorage("videoQuality") private var videoQualityRaw = VideoQuality.medium.rawValue
    @AppStorage("videoAfterCompress") private var videoAfterRaw = VideoAfterCompressBehavior.ask.rawValue
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var cacheClearedAlert = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Tema") {
                    Picker("Tema", selection: $themeRaw) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Capturas") {
                    Picker("Borrar las de hace más de", selection: $ageRaw) {
                        ForEach(ScreenshotAge.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                }

                Section("Videos") {
                    Picker("Calidad al comprimir", selection: $videoQualityRaw) {
                        ForEach(VideoQuality.allCases) { q in
                            Text("\(q.title) (\(q.subtitle))").tag(q.rawValue)
                        }
                    }
                    Picker("Al terminar", selection: $videoAfterRaw) {
                        ForEach(VideoAfterCompressBehavior.allCases) { b in
                            Text(b.title).tag(b.rawValue)
                        }
                    }
                }

                Section("Borrado") {
                    Toggle(
                        "Confirmar antes de borrar",
                        isOn: Binding(get: { !skipConfirm }, set: { skipConfirm = !$0 })
                    )
                    Button("Abrir Fotos (Eliminados recientemente)") {
                        if let url = URL(string: "photos-redirect://") {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                Section("Duplicados") {
                    Button("Reiniciar caché de análisis", role: .destructive) {
                        analyzer.clearCache()
                        cacheClearedAlert = true
                    }
                }

                if library.status == .limited {
                    Section {
                        Button("Dar acceso a todas las fotos") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    } footer: {
                        Text("Ahora la app solo ve una parte de tu galería.")
                    }
                }
            }
            .navigationTitle("Ajustes")
            .alert("Caché borrada", isPresented: $cacheClearedAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("El próximo análisis volverá a revisar toda tu galería.")
            }
        }
    }
}
