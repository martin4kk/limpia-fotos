import SwiftUI

struct LargeFilesView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var threshold: LargeFileThreshold = .mb30
    @State private var items: [MediaItem] = []
    @State private var selected = Set<String>()
    @State private var loading = false
    @State private var previewItem: MediaItem?
    @State private var request: DeleteRequest?
    @State private var resultText: String?

    private var selectedItems: [MediaItem] { items.filter { selected.contains($0.id) } }
    private var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }
    private var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Tamaño mínimo", selection: $threshold) {
                ForEach(LargeFileThreshold.allCases) { t in
                    Text(t.title).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color(.systemGroupedBackground))

            if loading {
                Spacer()
                ProgressView("Buscando archivos pesados…")
                Spacer()
            } else if items.isEmpty {
                ContentUnavailableView(
                    "Sin archivos tan pesados",
                    systemImage: "checkmark.seal.fill",
                    description: Text("No tenés fotos ni videos de \(threshold.title) o más.")
                )
            } else {
                List {
                    Section("\(items.count) archivos · \(Format.bytes(totalBytes)) en total") {
                        ForEach(items) { item in
                            row(item)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Archivos pesados")
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selected.count == items.count ? "Ninguno" : "Todos") {
                        if selected.count == items.count {
                            selected = []
                        } else {
                            selected = Set(items.filter { !$0.isFavorite }.map(\.id))
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .task(id: threshold.rawValue) { await load() }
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
                    Task { await performDelete(req.items) }
                },
                onCancel: { request = nil }
            )
        }
        .resultAlert($resultText)
    }

    private func row(_ item: MediaItem) -> some View {
        let isSelected = selected.contains(item.id)
        return HStack(spacing: 12) {
            Button {
                if isSelected {
                    selected.remove(item.id)
                } else {
                    selected.insert(item.id)
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .red : .secondary)
            }
            .buttonStyle(.plain)

            AssetThumbnail(asset: item.asset, pixels: 240)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomTrailing) {
                    if item.isVideo {
                        Text(Format.duration(item.asset.duration))
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                            .padding(3)
                    }
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(Format.bytes(item.sizeBytes))
                        .font(.headline)
                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                    }
                }
                Text("\(item.isVideo ? "Video" : (item.isLivePhoto ? "Live Photo" : "Foto")) · \(item.dimensionsText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let date = item.asset.creationDate {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Button {
                previewItem = item
            } label: {
                Image(systemName: "eye")
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var bottomBar: some View {
        if !selected.isEmpty {
            VStack {
                Button {
                    let list = selectedItems
                    if skipConfirm {
                        Task { await performDelete(list) }
                    } else {
                        request = DeleteRequest(items: list)
                    }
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
            .padding()
            .background(.ultraThinMaterial)
        }
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = true
        items = await library.loadLargeFiles(minBytes: threshold.rawValue)
        selected = []
        loading = false
    }

    private func performDelete(_ list: [MediaItem]) async {
        let bytes = list.reduce(0) { $0 + $1.sizeBytes }
        let ok = await library.delete(assets: list.map(\.asset))
        guard ok else { return }
        history.recordDeletion(category: "Archivos pesados", count: list.count, bytes: bytes)
        let ids = Set(list.map(\.id))
        items.removeAll { ids.contains($0.id) }
        selected.subtract(ids)
        resultText = "Liberaste \(Format.bytes(bytes)). Vaciá “Eliminados recientemente” en Fotos para completar la liberación."
    }
}
