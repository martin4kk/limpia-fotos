import AVKit
import Photos
import SwiftUI
import UIKit

struct MediaPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: PhotoLibraryService

    let item: MediaItem
    var onDelete: (() -> Void)? = nil

    @State private var fullImage: UIImage?
    @State private var player: AVPlayer?
    @State private var isFavorite: Bool = false
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ZStack {
                    Color.black
                        .clipShape(RoundedRectangle(cornerRadius: 20))

                    if item.isVideo {
                        if let player {
                            VideoPlayer(player: player)
                                .clipShape(RoundedRectangle(cornerRadius: 20))
                        } else {
                            ProgressView()
                                .tint(.white)
                        }
                    } else if let fullImage {
                        Image(uiImage: fullImage)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(scale)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { val in
                                        scale = min(4.0, max(1.0, lastScale * val))
                                    }
                                    .onEnded { _ in
                                        lastScale = scale
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.spring(response: 0.3)) {
                                    if scale > 1.2 {
                                        scale = 1.0
                                        lastScale = 1.0
                                    } else {
                                        scale = 2.4
                                        lastScale = 2.4
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 20))
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                metadataCard
            }
            .padding()
            .background(Color(.systemGroupedBackground))
            .navigationTitle(item.isVideo ? "Vista previa de video" : "Vista previa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            Task {
                                isFavorite = await library.toggleFavorite(asset: item.asset)
                            }
                        } label: {
                            Image(systemName: isFavorite ? "heart.fill" : "heart")
                                .foregroundStyle(isFavorite ? .pink : .primary)
                        }

                        if let fullImage {
                            ShareLink(
                                item: Image(uiImage: fullImage),
                                preview: SharePreview("Foto", image: Image(uiImage: fullImage))
                            )
                        }
                    }
                }
            }
            .task {
                isFavorite = item.asset.isFavorite
                if item.isVideo {
                    if let av = try? await VideoProcessingService.shared.loadAVAsset(for: item.asset) {
                        let p = AVPlayer(playerItem: AVPlayerItem(asset: av))
                        player = p
                        p.play()
                    }
                } else {
                    fullImage = await ImageLoader.shared.load(item.asset, pixels: 2400, fill: false)
                }
            }
            .onDisappear {
                player?.pause()
            }
        }
    }

    private var metadataCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                infoBadge(icon: "internaldrive", text: Format.bytes(item.sizeBytes))
                infoBadge(icon: "aspectratio", text: item.dimensionsText)
                if item.isVideo {
                    infoBadge(icon: "clock", text: Format.duration(item.asset.duration))
                } else if item.isLivePhoto {
                    infoBadge(icon: "livephoto", text: "Live")
                } else {
                    infoBadge(icon: "camera.aperture", text: item.megapixelsText)
                }
            }

            if let date = item.asset.creationDate {
                Text(date.formatted(date: .long, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let onDelete {
                Button(role: .destructive) {
                    dismiss()
                    onDelete()
                } label: {
                    Label("Marcar o eliminar (\(Format.bytes(item.sizeBytes)))", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
            }
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private func infoBadge(icon: String, text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}
