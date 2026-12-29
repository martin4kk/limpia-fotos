import AVKit
import Photos
import SwiftUI
import UIKit

@MainActor
final class SwipeViewModel: ObservableObject {
    @Published var source: MediaSource = .screenshots
    @Published var sortOrder: SwipeSortOrder = .newest
    @Published private(set) var deck: [PHAsset] = []
    @Published private(set) var initialDeckCount: Int = 0
    @Published private(set) var pending: [MediaItem] = []
    @Published private(set) var loading = false

    private var history: [(asset: PHAsset, deleted: Bool)] = []
    private var kept = Set<String>()
    private let keptKey = "keptAssetIDs"

    var pendingBytes: Int64 { pending.reduce(0) { $0 + $1.sizeBytes } }
    var canUndo: Bool { !history.isEmpty }
    var reviewedCount: Int { max(0, initialDeckCount - deck.count) }

    func load(library: PhotoLibraryService, fixedMonth: MonthGroup? = nil) async {
        loading = true
        let src = source
        let order = sortOrder
        let keptSnapshot = Set(UserDefaults.standard.stringArray(forKey: keptKey) ?? [])
        kept = keptSnapshot

        let rawAssets: [PHAsset]
        if let fixedMonth {
            rawAssets = await library.loadAssetsForMonth(year: fixedMonth.year, month: fixedMonth.month)
        } else {
            rawAssets = await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.fetchAssets(for: src)
            }.value
        }

        let sorted = await Task.detached(priority: .userInitiated) {
            let unkept = rawAssets.filter { !keptSnapshot.contains($0.localIdentifier) }
            switch order {
            case .newest:
                return unkept.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            case .oldest:
                return unkept.sorted { ($0.creationDate ?? .distantFuture) < ($1.creationDate ?? .distantFuture) }
            case .largest:
                return unkept.sorted { PhotoLibraryService.fileSize(of: $0) > PhotoLibraryService.fileSize(of: $1) }
            case .random:
                return unkept.shuffled()
            }
        }.value

        deck = sorted
        initialDeckCount = sorted.count
        pending = []
        history = []
        loading = false
    }

    func resetKeptForCurrentDeck() {
        UserDefaults.standard.removeObject(forKey: keptKey)
        kept = []
    }

    func decide(delete: Bool) {
        guard let top = deck.first else { return }
        deck.removeFirst()
        history.append((asset: top, deleted: delete))
        if delete {
            pending.append(MediaItem(asset: top, sizeBytes: PhotoLibraryService.fileSize(of: top)))
        } else {
            kept.insert(top.localIdentifier)
            persistKept()
        }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        deck.insert(last.asset, at: 0)
        if last.deleted {
            pending.removeAll { $0.id == last.asset.localIdentifier }
        } else {
            kept.remove(last.asset.localIdentifier)
            persistKept()
        }
    }

    func clearPending() {
        pending = []
        history.removeAll { $0.deleted }
    }

    private func persistKept() {
        UserDefaults.standard.set(Array(kept), forKey: keptKey)
    }
}

struct SwipeReviewView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var cleaningHistory: CleaningHistoryService
    @StateObject private var vm = SwipeViewModel()
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    var fixedMonth: MonthGroup? = nil

    @State private var previewItem: MediaItem?
    @State private var request: DeleteRequest?
    @State private var resultText: String?
    @State private var topIsFavorite = false

    var body: some View {
        Group {
            if fixedMonth != nil {
                content
            } else {
                NavigationStack {
                    content
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 10) {
            if fixedMonth == nil {
                sourceBar
            }

            if !vm.loading && vm.initialDeckCount > 0 {
                progressHeader
            }

            ZStack {
                if vm.loading {
                    ProgressView("Preparando tarjetas…")
                } else if vm.deck.isEmpty {
                    emptyDeckView
                } else {
                    let cards = Array(vm.deck.prefix(2))
                    ForEach(cards.reversed(), id: \.localIdentifier) { asset in
                        let isTop = asset.localIdentifier == vm.deck.first?.localIdentifier
                        SwipeCard(
                            asset: asset,
                            isTop: isTop,
                            onInspect: {
                                previewItem = MediaItem(
                                    asset: asset,
                                    sizeBytes: PhotoLibraryService.fileSize(of: asset)
                                )
                            },
                            onDecision: { delete in
                                vm.decide(delete: delete)
                            }
                        )
                        .scaleEffect(isTop ? 1 : 0.95)
                    }
                }
            }
            .padding(.horizontal)

            controls
        }
        .padding(.bottom, 8)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(fixedMonth?.title ?? "Swipe")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if fixedMonth == nil {
                        NavigationLink {
                            MonthsCleanerView()
                        } label: {
                            Image(systemName: "calendar")
                        }
                    }

                    Menu {
                        Picker("Orden", selection: $vm.sortOrder) {
                            ForEach(SwipeSortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        Button("Volver a mostrar conservadas") {
                            vm.resetKeptForCurrentDeck()
                            Task { await vm.load(library: library, fixedMonth: fixedMonth) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle")
                    }
                }
            }
        }
        .task(id: "\(fixedMonth?.id ?? vm.source.rawValue)-\(vm.sortOrder.rawValue)-\(library.hasAccess)") {
            if library.hasAccess {
                await vm.load(library: library, fixedMonth: fixedMonth)
                syncTopFavorite()
            }
        }
        .onChange(of: vm.deck.first?.localIdentifier) { _, _ in
            syncTopFavorite()
            if vm.deck.isEmpty, let fixedMonth, vm.initialDeckCount > 0 {
                cleaningHistory.markMonthReviewed(fixedMonth.id)
            }
        }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item)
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

    private var sourceBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MediaSource.allCases) { src in
                    let active = vm.source == src
                    Button {
                        vm.source = src
                    } label: {
                        Label(src.rawValue, systemImage: src.icon)
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(active ? .white : .primary)
                            .background(
                                active ? Color.indigo : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.top, 4)
        }
    }

    private var progressHeader: some View {
        HStack(spacing: 10) {
            ProgressView(
                value: Double(vm.reviewedCount),
                total: Double(max(1, vm.initialDeckCount))
            )
            .tint(.indigo)

            Text("\(vm.reviewedCount)/\(vm.initialDeckCount)")
                .font(.caption.monospacedDigit().bold())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private var emptyDeckView: some View {
        ContentUnavailableView {
            Label("Todo revisado", systemImage: "checkmark.seal.fill")
        } description: {
            if vm.source == .onThisDay && fixedMonth == nil {
                Text("No quedan recuerdos de un día como hoy sin revisar.")
            } else {
                Text("Revisaste todos los elementos pendientes en esta vista.")
            }
        } actions: {
            Button("Reiniciar conservadas y volver a ver") {
                vm.resetKeptForCurrentDeck()
                Task { await vm.load(library: library, fixedMonth: fixedMonth) }
            }
            .buttonStyle(.bordered)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 20) {
                circleButton("xmark", color: .red) {
                    withAnimation { vm.decide(delete: true) }
                }
                .disabled(vm.deck.isEmpty)

                circleButton("arrow.uturn.backward", color: .gray, small: true) {
                    withAnimation { vm.undo() }
                }
                .disabled(!vm.canUndo)

                circleButton(topIsFavorite ? "heart.fill" : "heart", color: .pink, small: true) {
                    guard let top = vm.deck.first else { return }
                    Task {
                        topIsFavorite = await library.toggleFavorite(asset: top)
                    }
                }
                .disabled(vm.deck.isEmpty)

                circleButton("checkmark", color: .green) {
                    withAnimation { vm.decide(delete: false) }
                }
                .disabled(vm.deck.isEmpty)
            }

            if !vm.pending.isEmpty {
                Button {
                    askDelete()
                } label: {
                    Label(
                        "Borrar \(vm.pending.count) en papelera · liberás \(Format.bytes(vm.pendingBytes))",
                        systemImage: "trash.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .padding(.horizontal)
            } else {
                Text("← borrar   ·   ♥ favorita   ·   conservar →")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func syncTopFavorite() {
        topIsFavorite = vm.deck.first?.isFavorite ?? false
    }

    private func circleButton(
        _ icon: String,
        color: Color,
        small: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(small ? .title3.bold() : .title2.bold())
                .foregroundStyle(color)
                .frame(width: small ? 48 : 64, height: small ? 48 : 64)
                .background(.background, in: Circle())
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        }
    }

    private func askDelete() {
        let list = vm.pending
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
        cleaningHistory.recordDeletion(category: "Modo Swipe", count: list.count, bytes: bytes)
        vm.clearPending()
        resultText = "Liberaste \(Format.bytes(bytes)). Vaciá “Eliminados recientemente” en Fotos para completar la liberación."
    }
}

struct SwipeCard: View {
    let asset: PHAsset
    let isTop: Bool
    let onInspect: () -> Void
    let onDecision: (Bool) -> Void

    @State private var offset: CGSize = .zero
    @State private var sizeText = ""
    @State private var inlinePlayer: AVPlayer?
    @State private var isPlayingVideo = false

    private var drag: some Gesture {
        DragGesture()
            .onChanged { offset = $0.translation }
            .onEnded { value in
                let width = value.translation.width
                if abs(width) > 105 {
                    fling(toLeft: width < 0)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { offset = .zero }
                }
            }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26)
                .fill(Color(.secondarySystemGroupedBackground))

            if isPlayingVideo, let inlinePlayer {
                VideoPlayer(player: inlinePlayer)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .padding(8)
            } else {
                AssetThumbnail(asset: asset, pixels: 1200, fill: false)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) { caption }
        .overlay(alignment: .bottomTrailing) { actionPills }
        .overlay(alignment: .topLeading) {
            stamp("CONSERVAR", color: .green)
                .opacity(Double(max(0, offset.width) / 95))
        }
        .overlay(alignment: .topTrailing) {
            stamp("BORRAR", color: .red)
                .opacity(Double(max(0, -offset.width) / 95))
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .offset(x: offset.width, y: offset.height * 0.28)
        .rotationEffect(.degrees(Double(offset.width / 18)))
        .gesture(drag, including: isTop ? .all : .none)
        .task(id: asset.localIdentifier) {
            inlinePlayer?.pause()
            inlinePlayer = nil
            isPlayingVideo = false
            let target = asset
            let bytes = await Task.detached { PhotoLibraryService.fileSize(of: target) }.value
            sizeText = Format.bytes(bytes)
        }
        .onDisappear {
            inlinePlayer?.pause()
        }
    }

    private var caption: some View {
        HStack(spacing: 7) {
            if asset.mediaType == .video {
                Label(Format.duration(asset.duration), systemImage: "video.fill")
            } else if asset.mediaSubtypes.contains(.photoLive) {
                Image(systemName: "livephoto")
            }
            if let date = asset.creationDate {
                Text(date.formatted(date: .abbreviated, time: .omitted))
            }
            if !sizeText.isEmpty {
                Text("· \(sizeText)")
            }
        }
        .font(.caption.bold())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(18)
    }

    private var actionPills: some View {
        HStack(spacing: 8) {
            if asset.mediaType == .video && isTop {
                Button {
                    Task { await toggleVideo() }
                } label: {
                    Image(systemName: isPlayingVideo ? "pause.fill" : "play.fill")
                        .font(.subheadline.bold())
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            if isTop {
                Button(action: onInspect) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.bold())
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
        }
        .padding(18)
    }

    private func toggleVideo() async {
        if isPlayingVideo {
            inlinePlayer?.pause()
            isPlayingVideo = false
            return
        }
        if inlinePlayer == nil {
            if let av = try? await VideoProcessingService.shared.loadAVAsset(for: asset) {
                inlinePlayer = AVPlayer(playerItem: AVPlayerItem(asset: av))
            }
        }
        inlinePlayer?.play()
        isPlayingVideo = inlinePlayer != nil
    }

    private func stamp(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.title2.weight(.heavy))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 4))
            .rotationEffect(.degrees(-12))
            .padding(24)
    }

    private func fling(toLeft: Bool) {
        inlinePlayer?.pause()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeOut(duration: 0.20)) {
            offset = CGSize(width: toLeft ? -800 : 800, height: offset.height)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            onDecision(toLeft)
        }
    }
}
