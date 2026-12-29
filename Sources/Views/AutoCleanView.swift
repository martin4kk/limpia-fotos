import SwiftUI
import UIKit

struct AutoCleanView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var bgJobs: BackgroundJobService

    @AppStorage(AutoCleanDefaults.pilotEnabledKey) private var pilotEnabled = false
    @AppStorage(AutoCleanDefaults.compressVideosKey) private var compressVideos = true
    @AppStorage(AutoCleanDefaults.videoMinMBKey) private var videoMinMB = 45
    @AppStorage(AutoCleanDefaults.convertLiveKey) private var convertLive = true
    @AppStorage(AutoCleanDefaults.compressPhotosKey) private var compressPhotos = true
    @AppStorage(AutoCleanDefaults.photoMinMBKey) private var photoMinMB = 8
    @AppStorage(AutoCleanDefaults.includeDuplicatesKey) private var includeDuplicates = true
    @AppStorage(AutoCleanDefaults.includeBlurryKey) private var includeBlurry = true
    @AppStorage(AutoCleanDefaults.includeOldScreenshotsKey) private var includeOldScreenshots = true
    @AppStorage(AutoCleanDefaults.protectFavoritesKey) private var protectFavorites = true
    @AppStorage(AutoCleanDefaults.lastRunTimestampKey) private var lastRunTimestamp: Double = 0
    @AppStorage(AutoCleanDefaults.lastRunSummaryKey) private var lastRunSummary: String = ""

    @State private var previewItem: MediaItem?
    @State private var showQueueDetail = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroCard

                if !bgJobs.autoTrashQueue.isEmpty {
                    autoQueueCard
                }

                rulesCard

                shortcutsAutomationCard
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Piloto Automático")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pilotEnabled) { _, enabled in
            if enabled {
                bgJobs.requestNotificationPermissionIfNeeded()
                bgJobs.scheduleNextBackgroundAutoClean()
            } else {
                bgJobs.scheduleNextBackgroundAutoClean()
            }
        }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item) {
                bgJobs.removeItemFromAutoTrash(item.id)
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(
                            LinearGradient(
                                colors: [.indigo, .purple],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 50, height: 50)
                    Image(systemName: "bolt.badge.automatic.fill")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Limpieza Automática")
                        .font(.title3.bold())
                    Text("Podés minimizar la app o bloquear el iPhone: sigue trabajando sola y te avisa al terminar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $pilotEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modo automático continuo")
                        .font(.subheadline.bold())
                    Text("Optimiza periódicamente en segundo plano")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.indigo)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                bgJobs.startAutoClean(autoAskDeleteWhenFinished: true)
            } label: {
                Label(
                    bgJobs.isRunning ? "Trabajando en segundo plano…" : "Limpiar todo en automático ahora",
                    systemImage: bgJobs.isRunning ? "hourglass" : "sparkles"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(bgJobs.isRunning || !library.hasAccess)

            if lastRunTimestamp > 0 {
                let d = Date(timeIntervalSince1970: lastRunTimestamp)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Última ejecución: \(d.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    if !lastRunSummary.isEmpty {
                        Text(lastRunSummary)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }

    private var autoQueueCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Bandeja automática lista", systemImage: "tray.full.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Spacer()
                Text("\(bgJobs.autoTrashQueue.count) archivos")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }

            Text("Estos archivos pesados ya tienen su versión liviana guardada (o son duplicados/capturas viejas). Tocá abajo para liberar el espacio en un solo paso.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                Task { _ = await bgJobs.emptyAutoTrashNow() }
            } label: {
                Label(
                    "Liberar \(Format.bytes(bgJobs.autoTrashBytes)) ahora",
                    systemImage: "trash.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.large)

            HStack {
                Button(showQueueDetail ? "Ocultar lista" : "Revisar archivos incluidos") {
                    withAnimation { showQueueDetail.toggle() }
                }
                .font(.caption.bold())

                Spacer()

                Button("Descartar bandeja", role: .destructive) {
                    bgJobs.clearAutoTrashQueue()
                }
                .font(.caption)
            }

            if showQueueDetail {
                Divider()
                ForEach(bgJobs.autoTrashQueue.prefix(25)) { item in
                    HStack(spacing: 10) {
                        AssetThumbnail(asset: item.asset, pixels: 140)
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .onTapGesture { previewItem = item }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(Format.bytes(item.sizeBytes))
                                .font(.caption.bold())
                            Text(item.isVideo ? "Video original" : (item.isScreenshot ? "Captura antigua" : "Foto"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Conservar") {
                            bgJobs.removeItemFromAutoTrash(item.id)
                        }
                        .font(.caption2.bold())
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reglas del Piloto Automático")
                .font(.headline)

            Toggle("Proteger siempre mis Favoritas (♥)", isOn: $protectFavorites)
                .font(.subheadline.bold())
                .tint(.pink)

            Divider()

            Toggle("Comprimir videos pesados", isOn: $compressVideos)
                .font(.subheadline)
            if compressVideos {
                Picker("Videos desde", selection: $videoMinMB) {
                    Text("+25 MB").tag(25)
                    Text("+45 MB").tag(45)
                    Text("+80 MB").tag(80)
                    Text("+150 MB").tag(150)
                }
                .pickerStyle(.segmented)
            }

            Divider()

            Toggle("Convertir Live Photos a fotos fijas", isOn: $convertLive)
                .font(.subheadline)

            Divider()

            Toggle("Comprimir fotos gigantes en HEIC", isOn: $compressPhotos)
                .font(.subheadline)
            if compressPhotos {
                Picker("Fotos desde", selection: $photoMinMB) {
                    Text("+5 MB").tag(5)
                    Text("+8 MB").tag(8)
                    Text("+12 MB").tag(12)
                }
                .pickerStyle(.segmented)
            }

            Divider()

            Toggle("Limpiar duplicados exactos y ráfagas (IA)", isOn: $includeDuplicates)
                .font(.subheadline)

            Toggle("Limpiar fotos borrosas u oscuras (IA)", isOn: $includeBlurry)
                .font(.subheadline)

            Toggle("Limpiar capturas de hace +30 días", isOn: $includeOldScreenshots)
                .font(.subheadline)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    private var shortcutsAutomationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("100% automático cada noche (Atajos + SideStore)", systemImage: "moon.stars.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.indigo)

            Text("Limpia Fotos incluye una acción oficial en la app **Atajos (Shortcuts)** del iPhone llamada **“Ejecutar Limpieza Automática”**.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Abrí la app **Atajos** → pestaña **Automatización** → **+**.")
                Text("2. Elegí **Cargador** (*Al conectarse*) y marcá **Ejecutar de inmediato**.")
                Text("3. Agregá la acción **Limpia Fotos → Ejecutar Limpieza Automática** (y también *Refresh All Apps* de SideStore).")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }
}
