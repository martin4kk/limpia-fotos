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

    let item: MediaItem
    let onFinished: () -> Void

    @State private var baseImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var quarterTurns = 0
    @State private var crop: CropRatio = .original
    @State private var brightness: Double = 0
    @State private var contrast: Double = 1
    @State private var saving = false
    @State private var askDeleteOriginal = false
    @State private var resultText: String?

    private let ciContext = CIContext()

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ZStack {
                    Color(.secondarySystemGroupedBackground)
                    if let previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                VStack(spacing: 12) {
                    Picker("Recorte", selection: $crop) {
                        ForEach(CropRatio.allCases) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 12) {
                        Button {
                            quarterTurns = (quarterTurns + 1) % 4
                            refreshPreview()
                        } label: {
                            Label("Rotar 90°", systemImage: "rotate.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button("Restablecer") {
                            quarterTurns = 0
                            crop = .original
                            brightness = 0
                            contrast = 1
                            refreshPreview()
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack {
                        Image(systemName: "sun.max").foregroundStyle(.secondary)
                        Slider(value: $brightness, in: -0.35...0.35)
                    }

                    HStack {
                        Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary)
                        Slider(value: $contrast, in: 0.7...1.4)
                    }
                }
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 18))

                Button {
                    Task { await saveEdited() }
                } label: {
                    Label(saving ? "Guardando…" : "Guardar foto", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(saving || previewImage == nil)

                Spacer()
            }
            .padding()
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
                baseImage = await ImageLoader.shared.load(item.asset, pixels: 1800, fill: false)
                refreshPreview()
            }
            .onChange(of: crop) { _, _ in refreshPreview() }
            .onChange(of: brightness) { _, _ in refreshPreview() }
            .onChange(of: contrast) { _, _ in refreshPreview() }
            .confirmationDialog(
                "Foto guardada. ¿Querés borrar la original?",
                isPresented: $askDeleteOriginal,
                titleVisibility: .visible
            ) {
                Button("Borrar original", role: .destructive) {
                    Task {
                        _ = await library.delete(assets: [item.asset])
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

    @State private var mode = 0
    @State private var videos: [MediaItem] = []
    @State private var photos: [MediaItem] = []
    @State private var loading = false
    @State private var selectedVideo: MediaItem?
    @State private var selectedPhoto: MediaItem?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        VStack(spacing: 12) {
            Picker("Tipo", selection: $mode) {
                Text("Recortar video").tag(0)
                Text("Editar foto").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if loading {
                Spacer()
                ProgressView()
                Spacer()
            } else if mode == 0 {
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
            } else {
                if photos.isEmpty {
                    ContentUnavailableView("Sin fotos", systemImage: "photo")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(photos) { item in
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
        .navigationTitle("Editor rápido")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: library.hasAccess) { await load() }
        .sheet(item: $selectedVideo) { item in
            VideoTrimmerView(item: item) { Task { await load() } }
        }
        .sheet(item: $selectedPhoto) { item in
            PhotoQuickEditorView(item: item) { Task { await load() } }
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = videos.isEmpty && photos.isEmpty
        async let v = library.loadVideosBySize()
        async let p = library.loadRecentPhotos(limit: 200)
        videos = await v
        photos = await p
        loading = false
    }
}
