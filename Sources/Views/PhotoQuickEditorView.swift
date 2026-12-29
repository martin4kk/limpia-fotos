import CoreImage
import CoreImage.CIFilterBuiltins
import Photos
import SwiftUI
import UIKit

enum CropRatio: String, CaseIterable, Identifiable {
    case original = "Original"
    case square = "1:1"
    case fourThree = "4:3"
    case sixteenNine = "16:9"
    case nineSixteen = "9:16"

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .square: return 1.0
        case .fourThree: return 4.0 / 3.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

struct PhotoQuickEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService

    let item: MediaItem
    let onFinished: () -> Void

    @State private var baseImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var showOriginalHold = false
    @State private var quarterTurns = 0
    @State private var flipHorizontal = false
    @State private var crop: CropRatio = .original
    @State private var brightness: Double = 0
    @State private var contrast: Double = 1
    @State private var saturation: Double = 1
    @State private var saving = false
    @State private var askDeleteOriginal = false
    @State private var resultText: String?

    private let ciContext = CIContext()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ZStack {
                        Color(.secondarySystemGroupedBackground)
                        if let shown = (showOriginalHold ? baseImage : previewImage) {
                            Image(uiImage: shown)
                                .resizable()
                                .scaledToFit()
                                .padding(8)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(height: 310)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(alignment: .bottomTrailing) {
                        Text(showOriginalHold ? "ORIGINAL" : "Mantené pulsado para comparar")
                            .font(.caption2.bold())
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(10)
                    }
                    .onLongPressGesture(minimumDuration: 0.1, pressing: { pressing in
                        showOriginalHold = pressing
                    }, perform: {})

                    VStack(spacing: 12) {
                        Picker("Recorte", selection: $crop) {
                            ForEach(CropRatio.allCases) { r in
                                Text(r.rawValue).tag(r)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 10) {
                            Button {
                                quarterTurns = (quarterTurns + 1) % 4
                                refreshPreview()
                            } label: {
                                Label("Rotar", systemImage: "rotate.right")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                flipHorizontal.toggle()
                                refreshPreview()
                            } label: {
                                Label("Espejar", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button("Reset") {
                                quarterTurns = 0
                                flipHorizontal = false
                                crop = .original
                                brightness = 0
                                contrast = 1
                                saturation = 1
                                refreshPreview()
                            }
                            .buttonStyle(.bordered)
                        }

                        sliderRow(icon: "sun.max", label: "Brillo", value: $brightness, range: -0.35...0.35)
                        sliderRow(icon: "circle.lefthalf.filled", label: "Contraste", value: $contrast, range: 0.7...1.4)
                        sliderRow(icon: "drop.halffull", label: "Color", value: $saturation, range: 0.0...1.6)
                    }
                    .padding()
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))

                    Button {
                        Task { await saveEdited() }
                    } label: {
                        Label(saving ? "Guardando…" : "Guardar foto editada", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(saving || previewImage == nil)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Editar foto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                        .disabled(saving)
                }
            }
            .task {
                baseImage = await ImageLoader.shared.load(item.asset, pixels: 2200, fill: false)
                refreshPreview()
            }
            .onChange(of: crop) { _, _ in refreshPreview() }
            .onChange(of: brightness) { _, _ in refreshPreview() }
            .onChange(of: contrast) { _, _ in refreshPreview() }
            .onChange(of: saturation) { _, _ in refreshPreview() }
            .confirmationDialog(
                "Foto guardada. ¿Querés borrar la original?",
                isPresented: $askDeleteOriginal,
                titleVisibility: .visible
            ) {
                Button("Borrar original", role: .destructive) {
                    Task {
                        let ok = await library.delete(assets: [item.asset])
                        history.recordOptimization(
                            category: "Edición rápida",
                            count: 1,
                            savedBytes: 0,
                            deletedOriginal: ok
                        )
                        onFinished()
                        dismiss()
                    }
                }
                Button("Conservar ambas", role: .cancel) {
                    onFinished()
                    dismiss()
                }
            }
            .resultAlert($resultText)
        }
    }

    private func sliderRow(
        icon: String,
        label: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
            Slider(value: value, in: range)
        }
    }

    private func refreshPreview() {
        guard let baseImage else { return }
        previewImage = render(image: baseImage)
    }

    private func render(image: UIImage) -> UIImage? {
        guard var ciImage = CIImage(image: normalizedUp(image)) else { return image }

        if quarterTurns > 0 {
            let orient: CGImagePropertyOrientation
            switch quarterTurns % 4 {
            case 1: orient = .right
            case 2: orient = .down
            case 3: orient = .left
            default: orient = .up
            }
            ciImage = ciImage.oriented(orient)
        }

        if flipHorizontal {
            ciImage = ciImage.oriented(.upMirrored)
        }

        if let targetRatio = crop.ratio {
            let extent = ciImage.extent
            let currentRatio = extent.width / max(1, extent.height)
            let cropRect: CGRect
            if currentRatio > targetRatio {
                let newW = extent.height * targetRatio
                cropRect = CGRect(
                    x: extent.origin.x + (extent.width - newW) / 2,
                    y: extent.origin.y,
                    width: newW,
                    height: extent.height
                )
            } else {
                let newH = extent.width / targetRatio
                cropRect = CGRect(
                    x: extent.origin.x,
                    y: extent.origin.y + (extent.height - newH) / 2,
                    width: extent.width,
                    height: newH
                )
            }
            ciImage = ciImage.cropped(to: cropRect)
        }

        let filter = CIFilter.colorControls()
        filter.inputImage = ciImage
        filter.brightness = Float(brightness)
        filter.contrast = Float(contrast)
        filter.saturation = Float(saturation)
        let finalCI = filter.outputImage ?? ciImage

        guard let cg = ciContext.createCGImage(finalCI, from: finalCI.extent) else { return image }
        return UIImage(cgImage: cg)
    }

    private func normalizedUp(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private func saveEdited() async {
        guard let finalImage = previewImage else { return }
        saving = true
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetChangeRequest.creationRequestForAsset(from: finalImage)
                req.creationDate = item.asset.creationDate
                req.location = item.asset.location
                req.isFavorite = item.asset.isFavorite
            }
            saving = false
            askDeleteOriginal = true
        } catch {
            saving = false
            resultText = "No se pudo guardar la foto."
        }
    }
}

struct EditorHubView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService

    @State private var mode = 0
    @State private var photoQuality: PhotoCompressQuality = .balanced
    @State private var deleteCompressedOriginals = true
    @State private var selectedToCompress = Set<String>()
    @State private var compressingPhotos = false
    @State private var compressIdx = 0
    @State private var compressTotal = 0

    @State private var heavyPhotos: [MediaItem] = []
    @State private var recentPhotos: [MediaItem] = []
    @State private var videos: [MediaItem] = []
    @State private var loading = false
    @State private var selectedVideo: MediaItem?
    @State private var selectedPhoto: MediaItem?
    @State private var resultText: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    private var selectedPhotoItems: [MediaItem] {
        heavyPhotos.filter { selectedToCompress.contains($0.id) }
    }

    private var estimatedPhotoSavings: Int64 {
        photoQuality.estimatedSavedBytes(from: selectedPhotoItems.reduce(0) { $0 + $1.sizeBytes })
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("Herramienta", selection: $mode) {
                Text("Comprimir fotos").tag(0)
                Text("Editar foto").tag(1)
                Text("Recortar video").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if loading {
                Spacer()
                ProgressView()
                Spacer()
            } else if mode == 0 {
                photoCompressorSection
            } else if mode == 1 {
                photoEditorGrid
            } else {
                videoTrimmerList
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Compresor y editor")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if mode == 0 && !selectedToCompress.isEmpty && !compressingPhotos {
                VStack {
                    Button {
                        Task { await runPhotoBatchCompress() }
                    } label: {
                        Label(
                            "Comprimir \(selectedToCompress.count) fotos · ~\(Format.bytes(estimatedPhotoSavings))",
                            systemImage: "arrow.down.right.and.arrow.up.left"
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
        .overlay {
            if compressingPhotos {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView(
                            value: compressTotal > 0 ? Double(compressIdx) / Double(compressTotal) : 0
                        )
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                        Text("Optimizando foto \(compressIdx) de \(compressTotal)…")
                            .font(.headline)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
        .task(id: library.hasAccess) { await load() }
        .sheet(item: $selectedVideo) { item in
            VideoTrimmerView(item: item) { Task { await load() } }
        }
        .sheet(item: $selectedPhoto) { item in
            PhotoQuickEditorView(item: item) { Task { await load() } }
        }
        .resultAlert($resultText)
    }

    private var photoCompressorSection: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Nivel", selection: $photoQuality) {
                        ForEach(PhotoCompressQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text(photoQuality.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(selectedToCompress.isEmpty ? "Marcar top 15" : "Limpiar") {
                            if selectedToCompress.isEmpty {
                                selectedToCompress = Set(heavyPhotos.prefix(15).map(\.id))
                            } else {
                                selectedToCompress.removeAll()
                            }
                        }
                        .font(.caption.bold())
                    }

                    Toggle("Borrar originales al comprimir", isOn: $deleteCompressedOriginals)
                        .font(.caption.bold())
                }
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal)

                if heavyPhotos.isEmpty {
                    ContentUnavailableView("Sin fotos", systemImage: "photo")
                } else {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(heavyPhotos) { item in
                            let isSelected = selectedToCompress.contains(item.id)
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay { AssetThumbnail(asset: item.asset, pixels: 360) }
                                .overlay(alignment: .bottomLeading) {
                                    Text(Format.bytes(item.sizeBytes))
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.black.opacity(0.6), in: Capsule())
                                        .padding(5)
                                }
                                .overlay(alignment: .topTrailing) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isSelected ? Color.indigo : .white)
                                        .shadow(radius: 2)
                                        .padding(6)
                                }
                                .overlay {
                                    if isSelected {
                                        Color.indigo.opacity(0.24)
                                    }
                                }
                                .clipped()
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if isSelected {
                                        selectedToCompress.remove(item.id)
                                    } else {
                                        selectedToCompress.insert(item.id)
                                    }
                                }
                        }
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var photoEditorGrid: some View {
        Group {
            if recentPhotos.isEmpty {
                ContentUnavailableView("Sin fotos", systemImage: "photo")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(recentPhotos) { item in
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay { AssetThumbnail(asset: item.asset, pixels: 360) }
                                .clipped()
                                .contentShape(Rectangle())
                                .onTapGesture { selectedPhoto = item }
                        }
                    }
                }
            }
        }
    }

    private var videoTrimmerList: some View {
        Group {
            if videos.isEmpty {
                ContentUnavailableView("Sin videos", systemImage: "video.slash")
            } else {
                List(videos) { item in
                    Button {
                        selectedVideo = item
                    } label: {
                        HStack(spacing: 12) {
                            AssetThumbnail(asset: item.asset, pixels: 220)
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(Format.bytes(item.sizeBytes)).font(.headline)
                                Text(Format.duration(item.asset.duration))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "scissors").foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = videos.isEmpty && recentPhotos.isEmpty && heavyPhotos.isEmpty
        async let v = library.loadVideosBySize()
        async let p = library.loadRecentPhotos(limit: 180)
        async let h = library.loadPhotosBySize(limit: 180)
        videos = await v
        recentPhotos = await p
        heavyPhotos = await h
        loading = false
    }

    private func runPhotoBatchCompress() async {
        let targets = selectedPhotoItems
        guard !targets.isEmpty else { return }
        compressingPhotos = true
        compressTotal = targets.count
        compressIdx = 0

        var successes: [VideoOperationResult] = []
        for (i, item) in targets.enumerated() {
            compressIdx = i + 1
            if let res = try? await library.compressPhoto(item: item, quality: photoQuality) {
                successes.append(res)
            }
        }

        if successes.isEmpty {
            compressingPhotos = false
            resultText = "Esas fotos ya estaban optimizadas y no podían reducirse más."
            return
        }

        let totalSaved = successes.reduce(Int64(0)) { $0 + $1.savedBytes }
        var deletedOk = false
        if deleteCompressedOriginals {
            deletedOk = await library.delete(assets: successes.map(\.originalItem.asset))
        }

        history.recordOptimization(
            category: "Compresión de fotos",
            count: successes.count,
            savedBytes: totalSaved,
            deletedOriginal: deletedOk
        )

        selectedToCompress.removeAll()
        compressingPhotos = false
        await load()

        if deletedOk {
            resultText = "Comprimiste \(successes.count) fotos en HEIC y ganaste \(Format.bytes(totalSaved)). Vaciá “Eliminados recientemente” en Fotos."
        } else {
            resultText = "Se guardaron \(successes.count) copias optimizadas en tu galería."
        }
    }
}
