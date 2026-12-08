import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @AppStorage("screenshotAgeDays") private var ageRaw = ScreenshotAge.months6.rawValue
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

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
        }
    }
}
