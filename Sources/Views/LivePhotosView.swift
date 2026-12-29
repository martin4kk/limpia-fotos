import SwiftUI

struct LivePhotosView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService

    @State private var items: [MediaItem] = []
    @State private var selected = Set<String>()
    @State private var loading = false
    @State private var converting = false
    @State private var currentIndex = 0
    @State private var totalToConvert = 0
    @State private var previewItem: MediaItem?
    @State private var deleteOriginals = true
    @State private var resultText: String?
    @State private var errorText: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    private var selectedItems: [MediaItem] { items.filter { selected.contains($0.id) } }
    private var estimatedSavings: Int64 {
        Int64((Double(selectedItems.reduce(0) { $0 + $1.sizeBytes }) * 0.62).rounded())
    }
    private var totalEstimatedSavings: Int64 {
        Int64((Double(items.reduce(0) { $0 + $1.sizeBytes }) * 0.62).rounded())
    }

    var body: some View {
        Group {
            if loading {
                ProgressView("Buscando Live Photos…")
            } else if items.isEmpty {
                ContentUnavailableView(
                    "Sin Live Photos",
                    systemImage: "livephoto.slash",
                    description: Text("No tenés Live Photos pendientes de optimizar.")
                )
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        headerCard

                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(items) { item in
                                cell(item)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Live Photos")
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selected.count == items.count ? "Ninguna" : "Todas") {
                        if selected.count == items.count {
                            selected = []
                        } else {
                            selected = Set(items.map(\.id))
                        }
                    }
                    .disabled(converting)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .overlay { convertingOverlay }
        .task { await load() }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item)
        }
        .resultAlert($resultText)
        .alert(
            "Atención",
            isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(items.count) Live Photos", systemImage: "livephoto")
                    .font(.subheadline.bold())
                Spacer()
                Text("Ahorro potencial: ~\(Format.bytes(totalEstimatedSavings))")
                    .font(.caption.bold())
                    .foregroundStyle(.teal)
            }
            Text("Extrae la foto original en máxima calidad conservando fecha, ubicación y favoritos, y elimina el clip de video oculto.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Borrar Live Photos originales al convertir", isOn: $deleteOriginals)
                .font(.caption.bold())
                .tint(.teal)
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func cell(_ item: MediaItem) -> some View {
        let isSelected = selected.contains(item.id)
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetThumbnail(asset: item.asset, pixels: 380) }
            .overlay(alignment: .bottomLeading) {
                Text(Format.bytes(item.sizeBytes))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(5)
            }
            .overlay(alignment: .topLeading) {
                Button {
                    previewItem = item
                } label: {
                    Image(systemName: "eye.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .teal : .white)
                    .shadow(radius: 2)
                    .padding(6)
            }
            .overlay {
                if isSelected {
                    Color.teal.opacity(0.24)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelected {
                    selected.remove(item.id)
                } else {
                    selected.insert(item.id)
                }
            }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if !selected.isEmpty && !converting {
            VStack {
                Button {
                    Task { await convertSelected() }
                } label: {
                    Label(
                        "Convertir \(selected.count) a foto fija · ~\(Format.bytes(estimatedSavings))",
                        systemImage: "livephoto.slash"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .controlSize(.large)
            }
            .padding()
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var convertingOverlay: some View {
        if converting {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView(
                        value: totalToConvert > 0 ? Double(currentIndex) / Double(totalToConvert) : 0
                    )
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                    Text("Convirtiendo \(currentIndex) de \(totalToConvert)…")
                        .font(.headline)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = true
        items = await library.loadLivePhotosBySize()
        selected = []
        loading = false
    }

    private func convertSelected() async {
        let targets = selectedItems
        guard !targets.isEmpty else { return }
        converting = true
        totalToConvert = targets.count
        currentIndex = 0

        var results: [VideoOperationResult] = []
        for (idx, item) in targets.enumerated() {
            currentIndex = idx + 1
            if let res = try? await library.convertLivePhotoToStill(item: item) {
                results.append(res)
            }
        }

        if results.isEmpty {
            converting = false
            errorText = "No se pudieron convertir las Live Photos seleccionadas."
            return
        }

        let totalSaved = results.reduce(Int64(0)) { $0 + $1.savedBytes }
        var deletedOk = false
        if deleteOriginals {
            deletedOk = await library.delete(assets: results.map(\.originalItem.asset))
        }

        history.recordOptimization(
            category: "Live Photos a fijas",
            count: results.count,
            savedBytes: totalSaved,
            deletedOriginal: deletedOk
        )

        converting = false
        await load()

        if deletedOk {
            resultText = "Convertiste \(results.count) Live Photos y ganaste \(Format.bytes(totalSaved)). Vaciá “Eliminados recientemente” en Fotos."
        } else {
            resultText = "Se guardaron \(results.count) fotos fijas en tu galería."
        }
    }
}
