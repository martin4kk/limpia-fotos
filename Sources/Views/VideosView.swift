import SwiftUI

struct VideosView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @AppStorage("videoQuality") private var qualityRaw = VideoQuality.medium.rawValue
    @AppStorage("videoAfterCompress") private var afterRaw = VideoAfterCompressBehavior.ask.rawValue

    @State private var items: [MediaItem] = []
    @State private var loading = false
    @State private var compressingItem: MediaItem?
    @State private var progress: Double = 0
    @State private var pendingResult: VideoOperationResult?
    @State private var trimTarget: MediaItem?
    @State private var resultText: String?
    @State private var errorText: String?

    private var quality: VideoQuality { VideoQuality(rawValue: qualityRaw) ?? .medium }
    private var afterBehavior: VideoAfterCompressBehavior {
        VideoAfterCompressBehavior(rawValue: afterRaw) ?? .ask
    }
    private var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    private var totalEstimatedSavings: Int64 { quality.estimatedSavedBytes(from: totalBytes) }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Cargando videos…")
                } else if items.isEmpty {
                    ContentUnavailableView(
                        "Sin videos",
                        systemImage: "video.slash",
                        description: Text("No se encontraron videos en tu galería.")
                    )
                } else {
                    List {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker("Calidad", selection: $qualityRaw) {
                                    ForEach(VideoQuality.allCases) { q in
                                        Text(q.title).tag(q.rawValue)
                                    }
                                }
                                .pickerStyle(.segmented)

                                HStack {
                                    Text(quality.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("Ahorro aprox.: \(Format.bytes(totalEstimatedSavings))")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Section("\(items.count) videos · \(Format.bytes(totalBytes))") {
                            ForEach(items) { item in
                                videoRow(item)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Videos")
            .task(id: library.hasAccess) { await load() }
            .refreshable { await load() }
            .overlay { compressingOverlay }
            .sheet(item: $pendingResult) { res in
                AfterVideoOperationSheet(
                    title: "Video comprimido",
                    result: res,
                    onDeleteOriginal: { remember in
                        if remember { afterRaw = VideoAfterCompressBehavior.deleteOriginal.rawValue }
                        pendingResult = nil
                        Task { await deleteOriginal(res) }
                    },
                    onKeepBoth: { remember in
                        if remember { afterRaw = VideoAfterCompressBehavior.keepBoth.rawValue }
                        pendingResult = nil
                        resultText = "Copia comprimida guardada (\(Format.bytes(res.outputBytes)))."
                        Task { await load() }
                    }
                )
            }
            .sheet(item: $trimTarget) { item in
                VideoTrimmerView(item: item) {
                    Task { await load() }
                }
            }
            .resultAlert($resultText)
            .alert(
                "No se pudo comprimir",
                isPresented: Binding(
                    get: { errorText != nil },
                    set: { if !$0 { errorText = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func videoRow(_ item: MediaItem) -> some View {
        let estSaved = quality.estimatedSavedBytes(from: item.sizeBytes)
        return HStack(spacing: 12) {
            AssetThumbnail(asset: item.asset, pixels: 240)
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomTrailing) {
                    Text(Format.duration(item.asset.duration))
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                        .padding(4)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(Format.bytes(item.sizeBytes))
                    .font(.headline)
                Text("-\(Format.bytes(estSaved)) aprox.")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                if let date = item.asset.creationDate {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    trimTarget = item
                } label: {
                    Image(systemName: "scissors")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.bordered)
                .disabled(compressingItem != nil)

                Button {
                    Task { await compress(item) }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(compressingItem != nil)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var compressingOverlay: some View {
        if compressingItem != nil {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                    Text("Comprimiendo… \(Int((progress * 100).rounded()))%")
                        .font(.headline)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = items.isEmpty
        items = await library.loadVideosBySize()
        loading = false
    }

    private func compress(_ item: MediaItem) async {
        compressingItem = item
        progress = 0
        do {
            let res = try await VideoProcessingService.shared.compress(item: item, quality: quality) { p in
                Task { @MainActor in progress = p }
            }
            compressingItem = nil

            switch afterBehavior {
            case .ask:
                pendingResult = res
            case .deleteOriginal:
                await deleteOriginal(res)
            case .keepBoth:
                resultText = "Copia guardada (\(Format.bytes(res.outputBytes)))."
                await load()
            }
        } catch {
            compressingItem = nil
            errorText = error.localizedDescription
        }
    }

    private func deleteOriginal(_ res: VideoOperationResult) async {
        let ok = await library.delete(assets: [res.originalItem.asset])
        await load()
        if ok {
            resultText = "Ganaste \(Format.bytes(res.savedBytes)). Vaciá “Eliminados recientemente” en Fotos para liberar el espacio en iCloud."
        } else {
            resultText = "Se guardó el video nuevo y se conservó el original."
        }
    }
}

struct AfterVideoOperationSheet: View {
    let title: String
    let result: VideoOperationResult
    let onDeleteOriginal: (Bool) -> Void
    let onKeepBoth: (Bool) -> Void

    @State private var remember = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)

            Text(title)
                .font(.title3.bold())

            HStack(spacing: 20) {
                VStack {
                    Text("Antes").font(.caption).foregroundStyle(.secondary)
                    Text(Format.bytes(result.originalBytes)).font(.headline)
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                VStack {
                    Text("Ahora").font(.caption).foregroundStyle(.secondary)
                    Text(Format.bytes(result.outputBytes)).font(.headline).foregroundStyle(.green)
                }
            }

            Text("Ganás \(Format.bytes(result.savedBytes)) al borrar el original")
                .font(.subheadline.bold())

            Toggle("Recordar mi elección", isOn: $remember)
                .padding(.horizontal, 8)

            HStack(spacing: 12) {
                Button("Conservar ambos") { onKeepBoth(remember) }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                Button("Borrar original", role: .destructive) { onDeleteOriginal(remember) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(24)
        .presentationDetents([.height(370)])
    }
}
