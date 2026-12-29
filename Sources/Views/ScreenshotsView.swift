import SwiftUI

private enum ScreenshotSort: String, CaseIterable, Identifiable {
    case largest = "Más pesadas"
    case oldest = "Más antiguas"
    case newest = "Más recientes"

    var id: String { rawValue }
}

struct ScreenshotsView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService
    @AppStorage("screenshotAgeDays") private var ageRaw = ScreenshotAge.all.rawValue
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var items: [MediaItem] = []
    @State private var sortOrder: ScreenshotSort = .oldest
    @State private var selected = Set<String>()
    @State private var loading = false
    @State private var previewItem: MediaItem?
    @State private var request: DeleteRequest?
    @State private var resultText: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    private var age: ScreenshotAge { ScreenshotAge(rawValue: ageRaw) ?? .all }
    private var sortedItems: [MediaItem] {
        switch sortOrder {
        case .largest:
            return items.sorted { $0.sizeBytes > $1.sizeBytes }
        case .oldest:
            return items.sorted { ($0.asset.creationDate ?? .distantFuture) < ($1.asset.creationDate ?? .distantFuture) }
        case .newest:
            return items.sorted { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        }
    }
    private var selectedItems: [MediaItem] { items.filter { selected.contains($0.id) } }
    private var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }
    private var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        Group {
            if loading {
                ProgressView("Buscando capturas…")
            } else if items.isEmpty {
                ContentUnavailableView(
                    "Sin capturas",
                    systemImage: "checkmark.circle",
                    description: Text("No hay capturas con este filtro de antigüedad.")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(sortedItems) { item in
                            cell(item)
                        }
                    }
                }
            }
        }
        .navigationTitle("Capturas")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if !items.isEmpty {
                        Button(selected.count == items.count ? "Ninguna" : "Todas") {
                            if selected.count == items.count {
                                selected = []
                            } else {
                                selected = Set(items.filter { !$0.isFavorite }.map(\.id))
                            }
                        }
                    }
                    Menu {
                        Section("Antigüedad") {
                            Picker("Antigüedad", selection: $ageRaw) {
                                ForEach(ScreenshotAge.allCases) { option in
                                    Text(option.title).tag(option.rawValue)
                                }
                            }
                        }
                        Section("Ordenar por") {
                            Picker("Orden", selection: $sortOrder) {
                                ForEach(ScreenshotSort.allCases) { opt in
                                    Text(opt.rawValue).tag(opt)
                                }
                            }
                        }
                    } label: {
                        Label(age.title, systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .task(id: "\(ageRaw)-\(library.hasAccess)") { await load() }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item) {
                selected.insert(item.id)
            }
        }
        .sheet(item: $request) { req in
            DeleteConfirmSheet(
                count: req.items.count,
                bytes: req.bytes,
                onConfirm: { remember in
                    if remember { skipConfirm = true }
                    request = nil
                    Task { await perform(req.items) }
                },
                onCancel: { request = nil }
            )
        }
        .resultAlert($resultText)
    }

    private func cell(_ item: MediaItem) -> some View {
        let isSelected = selected.contains(item.id)
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetThumbnail(asset: item.asset, pixels: 400) }
            .overlay(alignment: .bottomLeading) {
                Text(Format.bytes(item.sizeBytes))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(5)
            }
            .overlay(alignment: .topLeading) {
                Button {
                    previewItem = item
                } label: {
                    Image(systemName: "eye.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.red : Color.white)
                    .shadow(radius: 2)
                    .padding(6)
            }
            .overlay {
                if isSelected {
                    Color.red.opacity(0.24)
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
        if !items.isEmpty {
            VStack(spacing: 8) {
                if selected.isEmpty {
                    Text("\(items.count) capturas · \(Format.bytes(totalBytes))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        askDelete()
                    } label: {
                        Label(
                            "Eliminar \(selected.count) · liberás \(Format.bytes(selectedBytes))",
                            systemImage: "trash"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                }
            }
            .padding()
            .background(.ultraThinMaterial)
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = true
        items = await library.loadScreenshots(olderThan: age.days)
        selected = []
        loading = false
    }

    private func askDelete() {
        let list = selectedItems
        guard !list.isEmpty else { return }
        if skipConfirm {
            Task { await perform(list) }
        } else {
            request = DeleteRequest(items: list)
        }
    }

    private func perform(_ list: [MediaItem]) async {
        let bytes = list.reduce(0) { $0 + $1.sizeBytes }
        let ok = await library.delete(assets: list.map(\.asset))
        guard ok else { return }
        history.recordDeletion(category: "Capturas de pantalla", count: list.count, bytes: bytes)
        let ids = Set(list.map(\.id))
        items.removeAll { ids.contains($0.id) }
        selected.subtract(ids)
        resultText = "Liberaste \(Format.bytes(bytes)). Vaciá “Eliminados recientemente” en Fotos para recuperar el espacio."
    }
}
