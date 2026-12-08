import Photos
import SwiftUI
import UIKit

@MainActor
final class SwipeViewModel: ObservableObject {
    @Published var source: MediaSource = .screenshots
    @Published private(set) var deck: [PHAsset] = []
    @Published private(set) var pending: [MediaItem] = []
    @Published private(set) var loading = false

    private var history: [(asset: PHAsset, deleted: Bool)] = []
    private var kept = Set<String>()
    private let keptKey = "keptAssetIDs"

    var pendingBytes: Int64 { pending.reduce(0) { $0 + $1.sizeBytes } }
    var canUndo: Bool { !history.isEmpty }

    func load() async {
        loading = true
        let src = source
        let keptSnapshot = Set(UserDefaults.standard.stringArray(forKey: keptKey) ?? [])
        kept = keptSnapshot
        let assets = await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.fetchAssets(for: src).filter { !keptSnapshot.contains($0.localIdentifier) }
        }.value
        deck = assets
        pending = []
        history = []
        loading = false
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
    @StateObject private var vm = SwipeViewModel()
    @AppStorage("skipDeleteConfirm") private var skipConfirm = false

    @State private var request: DeleteRequest?
    @State private var resultText: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("Origen", selection: $vm.source) {
                    ForEach(MediaSource.allCases) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                ZStack {
                    if vm.loading {
                        ProgressView()
                    } else if vm.deck.isEmpty {
                        ContentUnavailableView(
                            "Todo revisado",
                            systemImage: "checkmark.seal",
                            description: Text("No quedan elementos en esta categoría.")
                        )
                    } else {
                        let cards = Array(vm.deck.prefix(2))
                        ForEach(cards.reversed(), id: \.localIdentifier) { asset in
                            let isTop = asset.localIdentifier == vm.deck.first?.localIdentifier
                            SwipeCard(asset: asset, isTop: isTop) { delete in
                                vm.decide(delete: delete)
                            }
                            .scaleEffect(isTop ? 1 : 0.95)
                        }
                    }
                }
                .padding(.horizontal)

                controls
            }
            .padding(.bottom, 8)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Swipe")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(vm.source.rawValue)-\(library.hasAccess)") {
                if library.hasAccess { await vm.load() }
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

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 28) {
                circleButton("xmark", color: .red) {
                    withAnimation { vm.decide(delete: true) }
                }
                circleButton("arrow.uturn.backward", color: .gray, small: true) {
                    withAnimation { vm.undo() }
                }
                .disabled(!vm.canUndo)
                circleButton("checkmark", color: .green) {
                    withAnimation { vm.decide(delete: false) }
                }
            }

            if !vm.pending.isEmpty {
                Button {
                    askDelete()
                } label: {
                    Label(
                        "Borrar \(vm.pending.count) · liberás \(Format.bytes(vm.pendingBytes))",
                        systemImage: "trash"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .padding(.horizontal)
            } else {
                Text("← borrar   ·   conservar →")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func circleButton(
        _ icon: String,
        color: Color,
        small: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(small ? .title3.bold() : .title.bold())
                .foregroundStyle(color)
                .frame(width: small ? 52 : 68, height: small ? 52 : 68)
                .background(.background, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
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
        vm.clearPending()
        resultText = "\(Format.bytes(bytes)) liberados. Para recuperarlos del todo, vaciá “Eliminados recientemente” en Fotos."
    }
}

struct SwipeCard: View {
    let asset: PHAsset
    let isTop: Bool
    let onDecision: (Bool) -> Void

    @State private var offset: CGSize = .zero
    @State private var sizeText = ""

    private var drag: some Gesture {
        DragGesture()
            .onChanged { offset = $0.translation }
            .onEnded { value in
                let width = value.translation.width
                if abs(width) > 110 {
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

            AssetThumbnail(asset: asset, pixels: 1200, fill: false)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .padding(8)
        }
        .overlay(alignment: .bottomLeading) { caption }
        .overlay(alignment: .topLeading) {
            stamp("CONSERVAR", color: .green)
                .opacity(Double(max(0, offset.width) / 100))
        }
        .overlay(alignment: .topTrailing) {
            stamp("BORRAR", color: .red)
                .opacity(Double(max(0, -offset.width) / 100))
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .offset(x: offset.width, y: offset.height * 0.3)
        .rotationEffect(.degrees(Double(offset.width / 18)))
        .gesture(drag, including: isTop ? .all : .none)
        .task(id: asset.localIdentifier) {
            let target = asset
            let bytes = await Task.detached { PhotoLibraryService.fileSize(of: target) }.value
            sizeText = Format.bytes(bytes)
        }
    }

    private var caption: some View {
        HStack(spacing: 8) {
            if asset.mediaType == .video {
                Label(Format.duration(asset.duration), systemImage: "video.fill")
            }
            if let date = asset.creationDate {
                Text(date.formatted(date: .abbreviated, time: .omitted))
            }
            if !sizeText.isEmpty {
                Text(sizeText)
            }
        }
        .font(.caption.bold())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(18)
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
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeOut(duration: 0.22)) {
            offset = CGSize(width: toLeft ? -800 : 800, height: offset.height)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onDecision(toLeft)
        }
    }
}
