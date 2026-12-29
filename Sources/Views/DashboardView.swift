import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @EnvironmentObject private var history: CleaningHistoryService
    @EnvironmentObject private var certReminder: CertificateReminderService
    @EnvironmentObject private var bgJobs: BackgroundJobService
    @AppStorage(AutoCleanDefaults.pilotEnabledKey) private var pilotEnabled = false
    let go: (AppTab) -> Void

    @State private var storage: DeviceStorageInfo? = Format.deviceStorage()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if library.hasAccess {
                        storageHeroCard
                        autoPilotHeroCard
                        mediaFootprintCard
                        if history.totalBytesFreed > 0 || history.pendingTrashBytes > 0 {
                            recoveryBannerCard
                        }
                        if certReminder.daysRemaining <= 3 {
                            certificateAlertCard
                        }
                        statsRow
                        smartActionsSection
                        toolsSection
                    } else {
                        accessCard
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Limpia Fotos")
            .toolbar {
                if library.hasAccess {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            library.refreshCounts()
                            library.triggerFootprintCalculation(force: true)
                            storage = Format.deviceStorage()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .onAppear {
                library.refreshCounts()
                storage = Format.deviceStorage()
            }
        }
    }

    private var storageHeroCard: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color(.tertiarySystemFill), lineWidth: 11)
                if let storage {
                    Circle()
                        .trim(from: 0, to: storage.usedFraction)
                        .stroke(
                            AngularGradient(
                                colors: [.indigo, .purple, storage.healthColor],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 11, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text("\(storage.usedPercentInt)%")
                            .font(.headline.bold())
                        Text("usado")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "internaldrive")
                        .font(.title2)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 84, height: 84)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Espacio del iPhone")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let storage {
                        Text(storage.healthTitle)
                            .font(.caption2.bold())
                            .foregroundStyle(storage.healthColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(storage.healthColor.opacity(0.14), in: Capsule())
                    }
                }

                if let storage {
                    Text("\(Format.bytes(storage.freeBytes)) libres")
                        .font(.title2.bold())
                    Text("En uso \(Format.bytes(storage.usedBytes)) de \(Format.bytes(storage.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Calculando…")
                        .font(.title3.bold())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }

    private var autoPilotHeroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13)
                        .fill(
                            LinearGradient(
                                colors: [.indigo, .purple],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)
                    Image(systemName: "bolt.badge.automatic.fill")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Piloto Automático")
                            .font(.headline)
                        if pilotEnabled {
                            Text("ACTIVO")
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                    Text("Comprime videos, Live Photos y fotos pesadas en 2º plano aunque minimices la app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    bgJobs.startAutoClean(autoAskDeleteWhenFinished: true)
                } label: {
                    Label(
                        bgJobs.isRunning ? "Ejecutando…" : "Limpiar solo ahora",
                        systemImage: "sparkles"
                    )
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(bgJobs.isRunning)

                NavigationLink {
                    AutoCleanView()
                } label: {
                    Text("Configurar")
                        .font(.subheadline.bold())
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    private var mediaFootprintCard: some View {
        let fp = library.footprint
        let total = max(1, fp.totalMediaBytes)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Tu galería ocupa", systemImage: "chart.bar.xaxis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if library.isCalculatingFootprint && !fp.isReady {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(Format.bytes(fp.totalMediaBytes))
                        .font(.headline.bold())
                }
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                HStack(spacing: 2) {
                    segmentBar(bytes: fp.videosBytes, total: total, width: w, color: .purple)
                    segmentBar(bytes: fp.photosBytes, total: total, width: w, color: .blue)
                    segmentBar(bytes: fp.livePhotosBytes, total: total, width: w, color: .teal)
                    segmentBar(bytes: fp.screenshotsBytes, total: total, width: w, color: .orange)
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)

            HStack(spacing: 12) {
                legendDot(title: "Videos", bytes: fp.videosBytes, color: .purple)
                legendDot(title: "Fotos", bytes: fp.photosBytes, color: .blue)
                legendDot(title: "Live", bytes: fp.livePhotosBytes, color: .teal)
                legendDot(title: "Capturas", bytes: fp.screenshotsBytes, color: .orange)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    private func segmentBar(bytes: Int64, total: Int64, width: CGFloat, color: Color) -> some View {
        let ratio = CGFloat(Double(max(0, bytes)) / Double(total))
        return Rectangle()
            .fill(color)
            .frame(width: max(ratio > 0 ? 6 : 0, width * ratio))
    }

    private func legendDot(title: String, bytes: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Text(Format.bytes(bytes))
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recoveryBannerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if history.totalBytesFreed > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "trophy.fill")
                        .foregroundStyle(.yellow)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ya recuperaste \(Format.bytes(history.totalBytesFreed))")
                            .font(.subheadline.bold())
                        Text("\(history.totalItemsCleaned) archivos limpiados · \(history.totalOptimizations) optimizados")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            if history.pendingTrashBytes > 0 {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "trash.slash.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Format.bytes(history.pendingTrashBytes)) en Eliminados recientemente")
                            .font(.caption.bold())
                        Text("Vaciá esa carpeta en Fotos para liberar el espacio al instante.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Vaciar") {
                        history.markTrashEmptied()
                        if let url = URL(string: "photos-redirect://") {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
            }
        }
        .padding(15)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var certificateAlertCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title2)
                .foregroundStyle(certReminder.statusColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(certReminder.statusTitle)
                    .font(.subheadline.bold())
                Text("Conectá o prendé tu PC con Sideloadly antes del \(certReminder.expirationDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Ver") {
                go(.settings)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var statsRow: some View {
        HStack(spacing: 10) {
            StatTile(icon: "photo", value: library.photoCount, label: "Fotos", color: .blue)
            StatTile(icon: "video", value: library.videoCount, label: "Videos", color: .purple)
            StatTile(icon: "livephoto", value: library.livePhotoCount, label: "Live", color: .teal)
            StatTile(icon: "camera.viewfinder", value: library.screenshotCount, label: "Capturas", color: .orange)
        }
    }

    private var smartActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Limpieza inteligente")
                .font(.headline)
                .padding(.horizontal, 4)

            ActionButton(
                title: "Duplicados, ráfagas y borrosas",
                subtitle: "IA elige la mejor foto y detecta tomas oscuras o movidas",
                badge: smartCleanupBadge,
                icon: "wand.and.stars",
                color: .indigo
            ) {
                go(.duplicates)
            }

            NavigationLink {
                LargeFilesView()
            } label: {
                ActionRowLabel(
                    title: "Archivos más pesados",
                    subtitle: "Videos y fotos gigantes que más espacio consumen",
                    badge: library.footprint.largeItemsCount > 0
                        ? "\(library.footprint.largeItemsCount) · \(Format.bytes(library.footprint.largeItemsBytes))"
                        : nil,
                    icon: "externaldrive.badge.exclamationmark",
                    color: .red
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                ScreenshotsView()
            } label: {
                ActionRowLabel(
                    title: "Limpiar capturas",
                    subtitle: "Filtrá por antigüedad o peso y borrá en un toque",
                    badge: library.screenshotCount > 0 ? "\(library.screenshotCount)" : nil,
                    icon: "camera.viewfinder",
                    color: .orange
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                LivePhotosView()
            } label: {
                ActionRowLabel(
                    title: "Convertir Live Photos a fijas",
                    subtitle: "Ahorrá hasta 70% de espacio sin perder la foto",
                    badge: library.livePhotoCount > 0 ? "\(library.livePhotoCount)" : nil,
                    icon: "livephoto.slash",
                    color: .teal
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                MonthsCleanerView()
            } label: {
                ActionRowLabel(
                    title: "Limpiar por meses",
                    subtitle: "Avanzá mes a mes con progreso guardado",
                    badge: history.reviewedMonths.isEmpty ? nil : "\(history.reviewedMonths.count) listos",
                    icon: "calendar.badge.checkmark",
                    color: .green
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compresión y herramientas")
                .font(.headline)
                .padding(.horizontal, 4)

            ActionButton(
                title: "Comprimir videos (individual o lote)",
                subtitle: "Reducí hasta un 80% el peso en HEVC / HD",
                badge: library.videoCount > 0 ? "\(library.videoCount)" : nil,
                icon: "film.stack",
                color: .purple
            ) {
                go(.videos)
            }

            ActionButton(
                title: "Modo Swipe rápido",
                subtitle: "Deslizá fotos, videos, pesados o “Un día como hoy”",
                badge: nil,
                icon: "hand.draw",
                color: .pink
            ) {
                go(.swipe)
            }

            NavigationLink {
                EditorHubView()
            } label: {
                ActionRowLabel(
                    title: "Compresor de fotos y editor rápido",
                    subtitle: "Optimizá fotos pesadas, recortá videos y ajustá luz",
                    badge: nil,
                    icon: "slider.horizontal.3",
                    color: .blue
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var smartCleanupBadge: String? {
        let count = analyzer.groups.count + (analyzer.badPhotos.isEmpty ? 0 : 1)
        if count == 0 { return nil }
        let bytes = analyzer.totalPotentialSavedBytes + analyzer.totalBadPhotosBytes
        return bytes > 0 ? Format.bytes(bytes) : "\(analyzer.groups.count)"
    }

    private var accessCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text("Permití acceso a tu galería")
                .font(.title3.bold())
            Text("Todo el análisis de espacio, duplicados y compresión ocurre 100% en tu iPhone, sin subir nada a internet.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if library.status == .notDetermined {
                Button("Permitir acceso") {
                    Task { await library.requestAccess() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button("Abrir Ajustes") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct StatTile: View {
    let icon: String
    let value: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.subheadline.bold()).foregroundStyle(color)
            Text("\(value)").font(.headline.bold()).minimumScaleFactor(0.6).lineLimit(1)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct ActionButton: View {
    let title: String
    let subtitle: String
    let badge: String?
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ActionRowLabel(title: title, subtitle: subtitle, badge: badge, icon: icon, color: color)
        }
        .buttonStyle(.plain)
    }
}

struct ActionRowLabel: View {
    let title: String
    var subtitle: String? = nil
    let badge: String?
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(color)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            if let badge {
                Text(badge)
                    .font(.caption2.bold())
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(color.opacity(0.13), in: Capsule())
            }
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }
}
