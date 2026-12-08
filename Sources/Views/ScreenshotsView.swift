import SwiftUI

struct ScreenshotsView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @AppStorage("screenshotAgeDays") private var ageRaw = ScreenshotAge.months6.rawValue
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var items: [MediaItem] = []
    @State private var selected = Set<String>()
    @State private var loading = false
    @State private var request: DeleteRequest?
    @State private var resultText: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    private var age: ScreenshotAge { ScreenshotAge(rawValue: ageRaw) ?? .months6 }
    private var selectedItems: [MediaItem] { items.filter { selected.contains($0.id) } }
    private var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }
    private var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Buscando…")
                } else if items.isEmpty {
                    ContentUnavailableView(
                        "Sin capturas",
                        systemImage: "checkmark.circle",
                        description: Text("No hay capturas con este filtro.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(items) { item in
                                cell(item)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Capturas")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !items.isEmpty {
                        Button(selected.count == items.count ? "Ninguna" : "Todas") {
                            if selected.count == items.count {
                                selected = []
                            } else {
                                selected = Set(items.map(\.id))
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Antigüedad", selection: $ageRaw) {
                            ForEach(ScreenshotAge.allCases) { option in
                                Text(option.title).tag(option.rawValue)
                            }
                        }
                    } label: {
                        Label(age.title, systemImage: "calendar")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .task(id: "\(ageRaw)-\(library.hasAccess)") { await load() }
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

    private func cell(_ item: MediaItem) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetThumbnail(asset: item.asset, pixels: 400) }
            .overlay(alignment: .topTrailing) {
                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(item.id) ? Color.accentColor : Color.white)
                    .shadow(radius: 2)
                    .padding(6)
            }
            .overlay {
                if selected.contains(item.id) {
                    Color.accentColor.opacity(0.25)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                if selected.contains(item.id) {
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
        let ids = Set(list.map(\.id))
        items.removeAll { ids.contains($0.id) }
        selected.subtract(ids)
        resultText = "\(Format.bytes(bytes)) liberados. Para recuperarlos del todo, vaciá “Eliminados recientemente” en Fotos."
    }
}
