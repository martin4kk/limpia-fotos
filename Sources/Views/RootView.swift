import SwiftUI

enum AppTab: Hashable {
    case home, duplicates, videos, swipe, settings
}

struct RootView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @EnvironmentObject private var history: CleaningHistoryService
    @EnvironmentObject private var bgJobs: BackgroundJobService
    @AppStorage("videoAfterCompress") private var afterRaw = VideoAfterCompressBehavior.ask.rawValue

    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(go: { tab = $0 })
                .tabItem { Label("Espacio", systemImage: "sparkles") }
                .tag(AppTab.home)

            DuplicatesView()
                .tabItem { Label("IA Limpieza", systemImage: "square.on.square") }
                .tag(AppTab.duplicates)

            VideosView()
                .tabItem { Label("Videos", systemImage: "film.stack") }
                .tag(AppTab.videos)

            SwipeReviewView()
                .tabItem { Label("Swipe", systemImage: "hand.draw") }
                .tag(AppTab.swipe)

            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .overlay(alignment: .bottom) {
            floatingBackgroundBanner
                .padding(.bottom, 56)
                .padding(.horizontal, 12)
        }
        .task { library.refreshCounts() }
        .sheet(item: $bgJobs.pendingSingleVideoResult) { res in
            AfterVideoOperationSheet(
                title: "Video comprimido",
                result: res,
                onDeleteOriginal: { remember in
                    if remember { afterRaw = VideoAfterCompressBehavior.deleteOriginal.rawValue }
                    bgJobs.pendingSingleVideoResult = nil
                    Task {
                        let ok = await library.delete(assets: [res.originalItem.asset])
                        history.recordOptimization(
                            category: "Video comprimido",
                            count: 1,
                            savedBytes: res.savedBytes,
                            deletedOriginal: ok
                        )
                        if ok {
                            bgJobs.latestCompletionMessage = "Ganaste \(Format.bytes(res.savedBytes)). Vaciá “Eliminados” en Fotos."
                        }
                    }
                },
                onKeepBoth: { remember in
                    if remember { afterRaw = VideoAfterCompressBehavior.keepBoth.rawValue }
                    bgJobs.pendingSingleVideoResult = nil
                    history.recordOptimization(
                        category: "Video comprimido",
                        count: 1,
                        savedBytes: res.savedBytes,
                        deletedOriginal: false
                    )
                    bgJobs.latestCompletionMessage = "Copia comprimida guardada (\(Format.bytes(res.outputBytes)))."
                }
            )
        }
        .sheet(item: $bgJobs.pendingBatchVideoResult) { batch in
            AfterBatchVideoSheet(
                batch: batch,
                onDeleteOriginals: {
                    bgJobs.pendingBatchVideoResult = nil
                    Task {
                        let ok = await library.delete(assets: batch.successes.map(\.originalItem.asset))
                        history.recordOptimization(
                            category: "Lote de videos",
                            count: batch.successes.count,
                            savedBytes: batch.totalSavedBytes,
                            deletedOriginal: ok
                        )
                        if ok {
                            bgJobs.latestCompletionMessage = "Comprimiste \(batch.successes.count) videos y liberaste \(Format.bytes(batch.totalSavedBytes))."
                        }
                    }
                },
                onKeepBoth: {
                    bgJobs.pendingBatchVideoResult = nil
                    history.recordOptimization(
                        category: "Lote de videos",
                        count: batch.successes.count,
                        savedBytes: batch.totalSavedBytes,
                        deletedOriginal: false
                    )
                    bgJobs.latestCompletionMessage = "Se guardaron \(batch.successes.count) videos comprimidos."
                }
            )
        }
        .resultAlert($bgJobs.latestCompletionMessage)
    }

    @ViewBuilder
    private var floatingBackgroundBanner: some View {
        if bgJobs.isRunning {
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(bgJobs.jobTitle)
                            .font(.caption.bold())
                        Text(bgJobs.jobDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Detener") {
                        bgJobs.cancelCurrentJob()
                    }
                    .font(.caption2.bold())
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                ProgressView(value: bgJobs.progress)
                    .progressViewStyle(.linear)
                    .tint(.indigo)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        } else if analyzer.isScanning && tab != .duplicates {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Escaneo IA en segundo plano")
                        .font(.caption.bold())
                    Text(analyzer.statusLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Ver") { tab = .duplicates }
                    .font(.caption2.bold())
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        } else if !bgJobs.autoTrashQueue.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bandeja automática lista")
                        .font(.caption.bold())
                    Text("\(bgJobs.autoTrashQueue.count) archivos · Liberás \(Format.bytes(bgJobs.autoTrashBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Liberar") {
                    Task { _ = await bgJobs.emptyAutoTrashNow() }
                }
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
    }
}
