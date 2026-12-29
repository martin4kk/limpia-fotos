import SwiftUI

private enum VideoSortOption: String, CaseIterable, Identifiable {
    case largest = "Más pesados"
    case longest = "Más largos"
    case newest = "Más recientes"

    var id: String { rawValue }
}

struct VideosView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService
    @AppStorage("videoQuality") private var qualityRaw = VideoQuality.medium.rawValue
    @AppStorage("videoAfterCompress") private var afterRaw = VideoAfterCompressBehavior.ask.rawValue

    @State private var items: [MediaItem] = []
    @State private var sortOption: VideoSortOption = .largest
    @State private var batchSelected = Set<String>()
    @State private var loading = false
    @State private var isProcessing = false
    @State private var batchStatusText = ""
    @State private var progress: Double = 0
    @State private var pendingResult: VideoOperationResult?
    @State private var pendingBatchResult: BatchVideoResult?
    @State private var trimTarget: MediaItem?
    @State private var previewTarget: MediaItem?
    @State private var resultText: String?
    @State private var errorText: String?

    private var quality: VideoQuality { VideoQuality(rawValue: qualityRaw) ?? .medium }
    private var afterBehavior: VideoAfterCompressBehavior {
        VideoAfterCompressBehavior(rawValue: afterRaw) ?? .ask
    }

    private var sortedItems: [MediaItem] {
        switch sortOption {
        case .largest:
            return items.sorted { $0.sizeBytes > $1.sizeBytes }
        case .longest:
            return items.sorted { $0.asset.duration > $1.asset.duration }
        case .newest:
            return items.sorted { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        }
    }

    private var selectedBatchItems: [MediaItem] {
        sortedItems.filter { batchSelected.contains($0.id) }
    }

    private var batchEstimatedSavings: Int64 {
        quality.estimatedSavedBytes(from: selectedBatchItems.reduce(0) { $0 + $1.sizeBytes })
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
                                    Text("Ahorro potencial: \(Format.bytes(totalEstimatedSavings))")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Section("\(items.count) videos · \(Format.bytes(totalBytes))") {
                            ForEach(sortedItems) { item in
                                videoRow(item)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Videos")
            .toolbar {
                if !items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            Button(batchSelected.isEmpty ? "Top 5" : "Limpiar") {
                                if batchSelected.isEmpty {
                                    batchSelected = Set(sortedItems.prefix(5).map(\.id))
                                } else {
                                    batchSelected.removeAll()
                                }
                            }
                            .disabled(isProcessing)

                            Menu {
                                Picker("Ordenar", selection: $sortOption) {
                                    ForEach(VideoSortOption.allCases) { opt in
                                        Text(opt.rawValue).tag(opt)
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.up.arrow.down.circle")
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { batchBottomBar }
            .task(id: library.hasAccess) { await load() }
            .refreshable { await load() }
            .overlay { compressingOverlay }
            .sheet(item: $previewTarget) { item in
                MediaPreviewSheet(item: item)
            }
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
                        history.recordOptimization(
                            category: "Video comprimido",
                            count: 1,
                            savedBytes: res.savedBytes,
                            deletedOriginal: false
                        )
                        resultText = "Copia comprimida guardada (\(Format.bytes(res.outputBytes)))."
                        Task { await load() }
                    }
                )
            }
            .sheet(item: $pendingBatchResult) { batch in
                AfterBatchVideoSheet(
                    batch: batch,
                    onDeleteOriginals: {
                        pendingBatchResult = nil
                        Task { await deleteBatchOriginals(batch) }
                    },
                    onKeepBoth: {
                        pendingBatchResult = nil
                        history.recordOptimization(
                            category: "Lote de videos",
                            count: batch.successes.count,
                            savedBytes: batch.totalSavedBytes,
                            deletedOriginal: false
                        )
                        resultText = "Se guardaron \(batch.successes.count) videos comprimidos."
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
        let isSelected = batchSelected.contains(item.id)

        return HStack(spacing: 10) {
            Button {
                if isSelected {
                    batchSelected.remove(item.id)
                } else {
                    batchSelected.insert(item.id)
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.indigo : .secondary)
            }
            .buttonStyle(.plain)

            AssetThumbnail(asset: item.asset, pixels: 240)
                .frame(width: 66, height: 66)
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
                .onTapGesture {
                    previewTarget = item
                }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(Format.bytes(item.sizeBytes))
                        .font(.headline)
                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.pink)
                    }
                }
                Text("-\(Format.bytes(estSaved)) aprox.")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                if let date = item.asset.creationDate {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button {
                    trimTarget = item
                } label: {
                    Image(systemName: "scissors")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .disabled(isProcessing)

                Button {
                    Task { await compress(item) }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var batchBottomBar: some View {
        if !batchSelected.isEmpty && !isProcessing {
            VStack {
                Button {
                    Task { await runBatchCompression() }
                } label: {
                    Label(
                        "Comprimir \(batchSelected.count) en lote · ahorrás ~\(Format.bytes(batchEstimatedSavings))",
                        systemImage: "bolt.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var compressingOverlay: some View {
        if isProcessing {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 230)
                    Text(batchStatusText.isEmpty ? "Comprimiendo… \(Int((progress * 100).rounded()))%" : batchStatusText)
                        .font(.headline)
                        .multilineTextAlignment(.center)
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
        isProcessing = true
        batchStatusText = ""
        progress = 0
        do {
            let res = try await VideoProcessingService.shared.compress(item: item, quality: quality) { p in
                Task { @MainActor in progress = p }
            }
            isProcessing = false

            switch afterBehavior {
            case .ask:
                pendingResult = res
            case .deleteOriginal:
                await deleteOriginal(res)
            case .keepBoth:
                history.recordOptimization(
                    category: "Video comprimido",
                    count: 1,
                    savedBytes: res.savedBytes,
                    deletedOriginal: false
                )
                resultText = "Copia guardada (\(Format.bytes(res.outputBytes)))."
                await load()
            }
        } catch {
            isProcessing = false
            errorText = error.localizedDescription
        }
    }

    private func runBatchCompression() async {
        let targets = selectedBatchItems
        guard !targets.isEmpty else { return }
        isProcessing = true
        progress = 0
        batchStatusText = "Preparando lote de \(targets.count) videos…"

        let batch = await VideoProcessingService.shared.compressBatch(
            items: targets,
            quality: quality
        ) { current, total, itemProg in
            Task { @MainActor in
                let overall = (Double(current - 1) + itemProg) / Double(max(1, total))
                progress = min(1.0, max(0, overall))
                batchStatusText = "Video \(current) de \(total) · \(Int((itemProg * 100).rounded()))%"
            }
        }

        isProcessing = false
        batchSelected.removeAll()

        if batch.successes.isEmpty {
            errorText = "Esos videos ya estaban muy optimizados y no se podían reducir más con esta calidad."
            return
        }

        switch afterBehavior {
        case .ask:
            pendingBatchResult = batch
        case .deleteOriginal:
            await deleteBatchOriginals(batch)
        case .keepBoth:
            history.recordOptimization(
                category: "Lote de videos",
                count: batch.successes.count,
                savedBytes: batch.totalSavedBytes,
                deletedOriginal: false
            )
            await load()
            resultText = "Se guardaron \(batch.successes.count) videos comprimidos."
        }
    }

    private func deleteOriginal(_ res: VideoOperationResult) async {
        let ok = await library.delete(assets: [res.originalItem.asset])
        history.recordOptimization(
            category: "Video comprimido",
            count: 1,
            savedBytes: res.savedBytes,
            deletedOriginal: ok
        )
        await load()
        if ok {
            resultText = "Ganaste \(Format.bytes(res.savedBytes)). Vaciá “Eliminados recientemente” en Fotos para liberar el espacio en iCloud."
        } else {
            resultText = "Se guardó el video nuevo y se conservó el original."
        }
    }

    private func deleteBatchOriginals(_ batch: BatchVideoResult) async {
        let originals = batch.successes.map(\.originalItem.asset)
        let ok = await library.delete(assets: originals)
        history.recordOptimization(
            category: "Lote de videos",
            count: batch.successes.count,
            savedBytes: batch.totalSavedBytes,
            deletedOriginal: ok
        )
        await load()
        if ok {
            resultText = "Comprimiste \(batch.successes.count) videos y ganaste \(Format.bytes(batch.totalSavedBytes)). Vaciá “Eliminados recientemente” en Fotos."
        } else {
            resultText = "Videos comprimidos guardados; se conservaron los originales."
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

struct AfterBatchVideoSheet: View {
    let batch: BatchVideoResult
    let onDeleteOriginals: () -> Void
    let onKeepBoth: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "bolt.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)

            Text("\(batch.successes.count) videos comprimidos")
                .font(.title3.bold())

            HStack(spacing: 20) {
                VStack {
                    Text("Antes").font(.caption).foregroundStyle(.secondary)
                    Text(Format.bytes(batch.totalOriginalBytes)).font(.headline)
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                VStack {
                    Text("Ahora").font(.caption).foregroundStyle(.secondary)
                    Text(Format.bytes(batch.totalOutputBytes)).font(.headline).foregroundStyle(.green)
                }
            }

            Text("Liberás \(Format.bytes(batch.totalSavedBytes)) al borrar los originales")
                .font(.subheadline.bold())

            if batch.skippedCount > 0 {
                Text("(\(batch.skippedCount) ya estaban optimizados y se omitieron)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Conservar ambos") { onKeepBoth() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                Button("Borrar originales", role: .destructive) { onDeleteOriginals() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(24)
        .presentationDetents([.height(360)])
    }
}
