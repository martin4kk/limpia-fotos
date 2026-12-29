import SwiftUI

private enum DuplicateFilterTab: String, CaseIterable, Identifiable {
    case all = "Todos"
    case exact = "Exactos"
    case bursts = "Ráfagas"
    case similar = "Similares"
    case blurry = "Borrosas"

    var id: String { rawValue }
}

struct DuplicatesView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var analyzer: DuplicateAnalyzerService
    @EnvironmentObject private var history: CleaningHistoryService
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var filterTab: DuplicateFilterTab = .all
    @State private var selectionRule: DuplicateSelectionRule = .bestQuality
    @State private var selectedForDeletion = Set<String>()
    @State private var previewItem: MediaItem?
    @State private var request: DeleteRequest?
    @State private var resultText: String?

    private var filteredGroups: [DuplicateGroup] {
        switch filterTab {
        case .all:
            return analyzer.groups
        case .exact:
            return analyzer.groups.filter { $0.kind == .exact }
        case .bursts:
            return analyzer.groups.filter { $0.kind == .burst }
        case .similar:
            return analyzer.groups.filter { $0.kind == .similar }
        case .blurry:
            return []
        }
    }

    private var allItemsById: [String: MediaItem] {
        var map: [String: MediaItem] = [:]
        for g in analyzer.groups {
            for sp in g.items { map[sp.id] = sp.item }
        }
        for bp in analyzer.badPhotos {
            map[bp.id] = bp.item
        }
        return map
    }

    private var selectedItems: [MediaItem] {
        selectedForDeletion.compactMap { allItemsById[$0] }
    }

    private var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + $1.sizeBytes }
    }

    private var hasAnyResults: Bool {
        !analyzer.groups.isEmpty || !analyzer.badPhotos.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if analyzer.isScanning {
                    scanningView
                } else if !hasAnyResults {
                    emptyView
                } else {
                    resultsContent
                }
            }
            .navigationTitle("IA Limpieza")
            .toolbar {
                if !analyzer.isScanning && library.hasAccess {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            if hasAnyResults {
                                Menu {
                                    Picker("Regla automática", selection: $selectionRule) {
                                        ForEach(DuplicateSelectionRule.allCases) { rule in
                                            Text(rule.rawValue).tag(rule)
                                        }
                                    }
                                    Button("Deseleccionar todo") {
                                        selectedForDeletion.removeAll()
                                    }
                                } label: {
                                    Image(systemName: "wand.and.stars")
                                }
                            }

                            Button {
                                analyzer.startScan()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .onChange(of: analyzer.groups.count) { _, _ in
                applySelectionRule()
            }
            .onChange(of: selectionRule) { _, _ in
                applySelectionRule()
            }
            .onAppear {
                if selectedForDeletion.isEmpty && !analyzer.groups.isEmpty {
                    applySelectionRule()
                }
            }
            .sheet(item: $previewItem) { item in
                MediaPreviewSheet(item: item) {
                    if selectedForDeletion.contains(item.id) {
                        selectedForDeletion.remove(item.id)
                    } else {
                        selectedForDeletion.insert(item.id)
                    }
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
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color(.tertiarySystemFill), lineWidth: 10)
                    .frame(width: 96, height: 96)
                Circle()
                    .trim(
                        from: 0,
                        to: analyzer.totalCount > 0
                            ? Double(analyzer.scannedCount) / Double(analyzer.totalCount)
                            : 0
                    )
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 96, height: 96)
                Image(systemName: "sparkles")
                    .font(.title)
                    .foregroundStyle(.indigo)
            }

            Text(analyzer.statusLabel)
                .font(.headline)

            Text("Analizando nitidez, rostros, duplicados exactos, ráfagas y fotos oscuras.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            Button("Detener", role: .cancel) {
                analyzer.cancel()
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
    }

    private var emptyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "wand.and.stars.inverse")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Escaneo inteligente con IA")
                .font(.title3.bold())
            Text("Detecta duplicados exactos, ráfagas, fotos parecidas y tomas borrosas o de bolsillo, conservando siempre tu mejor toma y tus favoritas.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Button {
                analyzer.startScan()
            } label: {
                Label("Analizar galería ahora", systemImage: "sparkles")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!library.hasAccess)
        }
        .padding()
    }

    private var resultsContent: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DuplicateFilterTab.allCases) { tab in
                        filterChip(tab)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }
            .background(Color(.systemGroupedBackground))

            ScrollView {
                LazyVStack(spacing: 16) {
                    if filterTab == .blurry {
                        blurrySection
                    } else {
                        if filteredGroups.isEmpty && filterTab != .all {
                            ContentUnavailableView(
                                "Sin resultados en \(filterTab.rawValue)",
                                systemImage: "checkmark.circle",
                                description: Text("Probá otra pestaña arriba.")
                            )
                            .padding(.top, 40)
                        } else {
                            ForEach(filteredGroups) { group in
                                groupCard(group)
                            }
                        }

                        if filterTab == .all && !analyzer.badPhotos.isEmpty {
                            blurrySection
                        }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
        }
    }

    private func filterChip(_ tab: DuplicateFilterTab) -> some View {
        let count: Int = {
            switch tab {
            case .all: return analyzer.groups.count + (analyzer.badPhotos.isEmpty ? 0 : 1)
            case .exact: return analyzer.groups.filter { $0.kind == .exact }.count
            case .bursts: return analyzer.groups.filter { $0.kind == .burst }.count
            case .similar: return analyzer.groups.filter { $0.kind == .similar }.count
            case .blurry: return analyzer.badPhotos.count
            }
        }()
        let active = filterTab == tab
        return Button {
            filterTab = tab
        } label: {
            HStack(spacing: 5) {
                Text(tab.rawValue)
                    .font(.caption.bold())
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(active ? Color.white.opacity(0.25) : Color(.tertiarySystemFill), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(active ? .white : .primary)
            .background(active ? Color.indigo : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let keepId = preferredKeepId(in: group)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(group.kind.rawValue)
                    .font(.caption.bold())
                    .foregroundStyle(group.kind.badgeColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(group.kind.badgeColor.opacity(0.14), in: Capsule())

                Spacer()

                Text("\(group.items.count) fotos · ahorrás \(Format.bytes(group.potentialSavedBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.items) { photo in
                        photoCard(photo: photo, isBest: photo.id == keepId, reasonLabel: nil)
                    }
                }
            }
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var blurrySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Fotos borrosas u oscuras", systemImage: "camera.metering.unknown")
                    .font(.headline)
                Spacer()
                if !analyzer.badPhotos.isEmpty {
                    let allBadSelected = analyzer.badPhotos.allSatisfy { selectedForDeletion.contains($0.id) }
                    Button(allBadSelected ? "Quitar" : "Marcar todas") {
                        let ids = analyzer.badPhotos.map(\.id)
                        if allBadSelected {
                            selectedForDeletion.subtract(ids)
                        } else {
                            selectedForDeletion.formUnion(ids)
                        }
                    }
                    .font(.caption.bold())
                }
            }

            if analyzer.badPhotos.isEmpty {
                ContentUnavailableView(
                    "Sin fotos borrosas detectadas",
                    systemImage: "sparkles",
                    description: Text("Tus fotos tienen buena nitidez e iluminación.")
                )
            } else {
                Text("\(analyzer.badPhotos.count) fotos detectadas · \(Format.bytes(analyzer.totalBadPhotosBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
                LazyVGrid(columns: cols, spacing: 12) {
                    ForEach(analyzer.badPhotos) { photo in
                        photoCard(
                            photo: photo,
                            isBest: false,
                            reasonLabel: photo.badReason?.rawValue ?? "Baja calidad",
                            flexibleWidth: true
                        )
                    }
                }
            }
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private func photoCard(
        photo: ScoredPhoto,
        isBest: Bool,
        reasonLabel: String?,
        flexibleWidth: Bool = false
    ) -> some View {
        let marked = selectedForDeletion.contains(photo.id)
        return VStack(spacing: 5) {
            AssetThumbnail(asset: photo.item.asset, pixels: 380)
                .frame(width: flexibleWidth ? nil : 132, height: 162)
                .frame(maxWidth: flexibleWidth ? .infinity : nil)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .topLeading) {
                    if isBest {
                        Label("Conservar", systemImage: "star.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.green, in: Capsule())
                            .padding(6)
                    } else if let reasonLabel {
                        Text(reasonLabel)
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.orange, in: Capsule())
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
                .overlay(alignment: .bottomLeading) {
                    Button {
                        previewItem = photo.item
                    } label: {
                        Image(systemName: "magnifyingglass.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if photo.item.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(6)
                    }
                }
                .overlay {
                    if marked {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.red, lineWidth: 2.5)
                            .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                    }
                }

            HStack(spacing: 4) {
                Text(Format.bytes(photo.item.sizeBytes))
                    .font(.caption2.bold())
                Text("· \(photo.item.megapixelsText)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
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
        if !analyzer.isScanning && hasAnyResults {
            VStack(spacing: 6) {
                if selectedForDeletion.isEmpty {
                    Text("\(analyzer.groups.count) grupos y \(analyzer.badPhotos.count) borrosas detectadas")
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

    private func preferredKeepId(in group: DuplicateGroup) -> String {
        if let fav = group.items.first(where: { $0.item.isFavorite }) {
            return fav.id
        }
        switch selectionRule {
        case .bestQuality:
            return group.bestId
        case .newest:
            return group.items.max(by: {
                ($0.item.asset.creationDate ?? .distantPast) < ($1.item.asset.creationDate ?? .distantPast)
            })?.id ?? group.bestId
        case .oldest:
            return group.items.min(by: {
                ($0.item.asset.creationDate ?? .distantFuture) < ($1.item.asset.creationDate ?? .distantFuture)
            })?.id ?? group.bestId
        }
    }

    private func applySelectionRule() {
        var next = Set<String>()
        for group in analyzer.groups {
            let keep = preferredKeepId(in: group)
            for photo in group.items where photo.id != keep && !photo.item.isFavorite {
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
        history.recordDeletion(category: "IA Duplicados y Borrosas", count: list.count, bytes: bytes)
        let ids = Set(list.map(\.id))
        analyzer.removeDeleted(ids: ids)
        selectedForDeletion.subtract(ids)
        resultText = "Liberaste \(Format.bytes(bytes)). Vaciá “Eliminados recientemente” en Fotos para recuperar el espacio en iCloud."
    }
}
