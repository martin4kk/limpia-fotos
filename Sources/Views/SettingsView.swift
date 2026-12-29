import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @EnvironmentObject private var history: CleaningHistoryService
    @EnvironmentObject private var certReminder: CertificateReminderService

    @AppStorage("appTheme") private var themeRaw = AppTheme.system.rawValue
    @AppStorage("screenshotAgeDays") private var ageRaw = ScreenshotAge.all.rawValue
    @AppStorage("videoQuality") private var videoQualityRaw = VideoQuality.medium.rawValue
    @AppStorage("videoAfterCompress") private var videoAfterRaw = VideoAfterCompressBehavior.ask.rawValue
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var infoAlertText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(certReminder.statusTitle, systemImage: "checkmark.shield.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(certReminder.statusColor)
                            Spacer()
                            Text("7 días")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }

                        ProgressView(value: certReminder.remainingFraction)
                            .tint(certReminder.statusColor)

                        Text("Instalado/renovado: \(certReminder.installDate.formatted(date: .abbreviated, time: .shortened)) · Vence: \(certReminder.expirationDate.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    Toggle(
                        "Avisarme antes de que venza (días 5 y 6)",
                        isOn: Binding(
                            get: { certReminder.remindersEnabled },
                            set: { enable in
                                if enable {
                                    Task { await certReminder.enableReminders() }
                                } else {
                                    certReminder.remindersEnabled = false
                                }
                            }
                        )
                    )

                    Button("Acabo de renovar certificado") {
                        certReminder.markRenewedToday()
                        infoAlertText = "Contador reiniciado a 7 días completos."
                    }

                    Button("Agregar repositorio oficial en SideStore") {
                        let sourceURL = "https://raw.githubusercontent.com/martin4kk/limpia-fotos/main/sidestore-source.json"
                        if let deepLink = URL(string: "sidestore://source?url=\(sourceURL)") {
                            UIApplication.shared.open(deepLink, options: [:]) { opened in
                                if !opened {
                                    UIPasteboard.general.string = sourceURL
                                    infoAlertText = "Enlace copiado al portapapeles. Pegalo en SideStore → Sources (+)."
                                }
                            }
                        }
                    }
                } header: {
                    Text("Certificado de 7 días (SideStore / Sideloadly)")
                } footer: {
                    Text("Con SideStore instalado en el iPhone, tus apps se renuevan solas por Wi-Fi sin necesidad de usar la PC.")
                }

                Section("Resumen de espacio recuperado") {
                    LabeledContent("Espacio liberado histórico", value: Format.bytes(history.totalBytesFreed))
                    LabeledContent("Elementos limpiados", value: "\(history.totalItemsCleaned)")
                    LabeledContent("Compresiones y mejoras", value: "\(history.totalOptimizations)")

                    if !history.entries.isEmpty {
                        DisclosureGroup("Ver últimas acciones (\(history.entries.count))") {
                            ForEach(history.entries.prefix(10)) { entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.category).font(.caption.bold())
                                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("+\(Format.bytes(entry.savedBytes))")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }

                    Button("Abrir Fotos para vaciar Eliminados recientemente") {
                        history.markTrashEmptied()
                        if let url = URL(string: "photos-redirect://") {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                Section("Apariencia") {
                    Picker("Tema", selection: $themeRaw) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.title).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Preferencias de limpieza") {
                    Picker("Filtro inicial de capturas", selection: $ageRaw) {
                        ForEach(ScreenshotAge.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }

                    Picker("Calidad al comprimir videos", selection: $videoQualityRaw) {
                        ForEach(VideoQuality.allCases) { q in
                            Text("\(q.title) (\(q.subtitle))").tag(q.rawValue)
                        }
                    }

                    Picker("Después de comprimir", selection: $videoAfterRaw) {
                        ForEach(VideoAfterCompressBehavior.allCases) { b in
                            Text(b.title).tag(b.rawValue)
                        }
                    }

                    Toggle(
                        "Confirmar antes de borrar",
                        isOn: Binding(get: { !skipConfirm }, set: { skipConfirm = !$0 })
                    )
                }

                Section("Mantenimiento") {
                    Button("Restablecer fotos conservadas en Swipe") {
                        UserDefaults.standard.removeObject(forKey: "keptAssetIDs")
                        infoAlertText = "Las fotos marcadas como conservadas volverán a aparecer en Swipe."
                    }

                    Button("Restablecer registro de archivos ya optimizados") {
                        OptimizedAssetsRegistry.shared.reset()
                        infoAlertText = "El Piloto Automático volverá a evaluar todos los archivos."
                    }

                    Button("Reiniciar caché de IA y duplicados", role: .destructive) {
                        analyzer.clearCache()
                        infoAlertText = "Caché reiniciada. El próximo escaneo analizará toda la galería."
                    }

                    Button("Reiniciar estadísticas de ahorro", role: .destructive) {
                        history.resetHistory()
                        infoAlertText = "Las estadísticas históricas se pusieron en cero."
                    }
                }

                if library.status == .limited {
                    Section {
                        Button("Permitir acceso a todas las fotos") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    } footer: {
                        Text("Actualmente la app solo tiene acceso parcial a tu galería.")
                    }
                }

                Section {
                    LabeledContent("Versión", value: "Limpia Fotos 4.0")
                    LabeledContent("Segundo plano y Atajos", value: "Activos")
                    LabeledContent("Privacidad", value: "100% procesamiento local")
                }
            }
            .navigationTitle("Ajustes")
            .alert(
                "Listo",
                isPresented: Binding(get: { infoAlertText != nil }, set: { if !$0 { infoAlertText = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(infoAlertText ?? "")
            }
        }
    }
}
