import SwiftUI

struct DuplicatesView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var selectedForDeletion = Set<String>()
    @State private var request: DeleteRequest?
    @State private var resultText: String?

    private var allItemsById: [String: MediaItem] {
        var map: [String: MediaItem] = [:]
        for g in analyzer.groups {
            for sp in g.items { map[sp.id] = sp.item }
        }
        return map
    }

    private var selectedItems: [MediaItem] {
        selectedForDeletion.compactMap { allItemsById[$0] }
    }

    private var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    var body: some View {
        NavigationStack {
            Group {
                if analyzer.isScanning {
                    scanningView
                } else if analyzer.groups.isEmpty {
                    emptyView
                } else {
                    groupsList
                }
            }
            .navigationTitle("Duplicados")
            .toolbar {
                if !analyzer.isScanning && library.hasAccess {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            analyzer.startScan()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .onChange(of: analyzer.groups.count) { _, _ in
                syncDefaultSelection()
            }
            .onAppear {
                if selectedForDeletion.isEmpty && !analyzer.groups.isEmpty {
                    syncDefaultSelection()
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
    }

    private var scanningView: some View {
        VStack(spacing: 16) {
            ProgressView(
                value: analyzer.totalCount > 0
                    ? Double(analyzer.scannedCount) / Double(analyzer.totalCount)
                    : 0
            )
            .progressViewStyle(.linear)
            .frame(maxWidth: 260)

            Text(analyzer.statusLabel)
                .font(.headline)

            Button("Detener", role: .cancel) {
                analyzer.cancel()
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
    }

    private var emptyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.on.square.badge.person.crop")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text("Buscar duplicados y similares")
                .font(.title3.bold())
            Text("Conserva automáticamente la mejor foto por nitidez y caras.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Button("Analizar galería") {
                analyzer.startScan()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!library.hasAccess)
        }
        .padding()
    }

    private var groupsList: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(analyzer.groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(group.kind.rawValue)
                                .font(.headline)
                            Spacer()
                            Text("\(group.items.count) fotos")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(group.items) { photo in
                                    photoCard(photo: photo, isBest: photo.id == group.bestId)
                                }
                            }
                        }
                    }
                    .padding()
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    private func photoCard(photo: ScoredPhoto, isBest: Bool) -> some View {
        let marked = selectedForDeletion.contains(photo.id)
        return VStack(spacing: 6) {
            AssetThumbnail(asset: photo.item.asset, pixels: 360)
                .frame(width: 126, height: 156)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .topLeading) {
                    if isBest {
                        Label("Mejor", systemImage: "star.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.green, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: marked ? "trash.circle.fill" : "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(marked ? .red : .green)
                        .background(.white, in: Circle())
                        .padding(6)
                }
                .overlay {
                    if marked {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.red.opacity(0.22))
                    }
                }

            Text(Format.bytes(photo.item.sizeBytes))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if marked {
                selectedForDeletion.remove(photo.id)
            } else {
                selectedForDeletion.insert(photo.id)
            }
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if !analyzer.isScanning && !analyzer.groups.isEmpty {
            VStack(spacing: 6) {
                if selectedForDeletion.isEmpty {
                    Text("\(analyzer.groups.count) grupos encontrados")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        askDelete()
                    } label: {
                        Label(
                            "Eliminar \(selectedForDeletion.count) · liberás \(Format.bytes(selectedBytes))",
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

    private func syncDefaultSelection() {
        var next = Set<String>()
        for group in analyzer.groups {
            for photo in group.items where photo.id != group.bestId {
                next.insert(photo.id)
            }
        }
        selectedForDeletion = next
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
        let ids = Set(list.map(\.id))
        analyzer.removeDeleted(ids: ids)
        selectedForDeletion.subtract(ids)
        resultText = "\(Format.bytes(bytes)) liberados. Vaciá “Eliminados recientemente” en Fotos para liberar el espacio en iCloud."
    }
}
