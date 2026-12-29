import AVKit
import SwiftUI

struct VideoTrimmerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService
    @AppStorage("videoAfterCompress") private var afterRaw = VideoAfterCompressBehavior.ask.rawValue

    let item: MediaItem
    let onFinished: () -> Void

    @State private var player: AVPlayer?
    @State private var duration: Double = 1
    @State private var startSec: Double = 0
    @State private var endSec: Double = 1
    @State private var loading = true
    @State private var exporting = false
    @State private var progress: Double = 0
    @State private var pendingResult: VideoOperationResult?
    @State private var resultText: String?
    @State private var errorText: String?

    private var afterBehavior: VideoAfterCompressBehavior {
        VideoAfterCompressBehavior(rawValue: afterRaw) ?? .ask
    }

    private var clipDuration: Double { max(0.5, endSec - startSec) }

    private var estimatedSavedBytes: Int64 {
        guard duration > 0, item.sizeBytes > 0 else { return 0 }
        let keptRatio = min(1.0, max(0.05, clipDuration / duration))
        return Int64((Double(item.sizeBytes) * (1.0 - keptRatio)).rounded())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if loading {
                    Spacer()
                    ProgressView("Cargando video…")
                    Spacer()
                } else if let player {
                    VideoPlayer(player: player)
                        .frame(maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 18))

                    VStack(spacing: 12) {
                        HStack {
                            Text("Inicio: \(Format.duration(startSec))")
                            Spacer()
                            Text("Tramo: \(Format.duration(clipDuration))").bold()
                            Spacer()
                            Text("Fin: \(Format.duration(endSec))")
                        }
                        .font(.caption)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Inicio").font(.caption2).foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { startSec },
                                    set: { v in
                                        startSec = min(v, max(0, endSec - 0.5))
                                        seek(to: startSec)
                                    }
                                ),
                                in: 0...max(1, duration)
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Fin").font(.caption2).foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { endSec },
                                    set: { v in
                                        endSec = max(v, min(duration, startSec + 0.5))
                                        seek(to: endSec)
                                    }
                                ),
                                in: 0...max(1, duration)
                            )
                        }

                        if estimatedSavedBytes > 0 {
                            Text("Ahorro aprox. al borrar el original: \(Format.bytes(estimatedSavedBytes))")
                                .font(.footnote.bold())
                                .foregroundStyle(.green)
                        }
                    }
                    .padding()
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))

                    Button {
                        Task { await exportTrim() }
                    } label: {
                        Label("Guardar recorte", systemImage: "scissors")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(exporting || clipDuration >= duration - 0.3)

                    Spacer()
                }
            }
            .padding()
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Recortar video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cerrar") { dismiss() }
                        .disabled(exporting)
                }
            }
            .task { await loadVideo() }
            .onDisappear { player?.pause() }
            .overlay {
                if exporting {
                    ZStack {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 220)
                            Text("Recortando… \(Int((progress * 100).rounded()))%")
                                .font(.headline)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
            .sheet(item: $pendingResult) { res in
                AfterVideoOperationSheet(
                    title: "Recorte guardado",
                    result: res,
                    onDeleteOriginal: { remember in
                        if remember { afterRaw = VideoAfterCompressBehavior.deleteOriginal.rawValue }
                        pendingResult = nil
                        Task { await finishAndDeleteOriginal(res) }
                    },
                    onKeepBoth: { remember in
                        if remember { afterRaw = VideoAfterCompressBehavior.keepBoth.rawValue }
                        pendingResult = nil
                        history.recordOptimization(
                            category: "Recorte de video",
                            count: 1,
                            savedBytes: res.savedBytes,
                            deletedOriginal: false
                        )
                        onFinished()
                        dismiss()
                    }
                )
            }
            .alert(
                "Listo",
                isPresented: Binding(
                    get: { resultText != nil },
                    set: {
                        if !$0 {
                            resultText = nil
                            onFinished()
                            dismiss()
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(resultText ?? "")
            }
            .alert(
                "Error",
                isPresented: Binding(
                    get: { errorText != nil },
                    set: { if !$0 { errorText = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func loadVideo() async {
        do {
            let avAsset = try await VideoProcessingService.shared.loadAVAsset(for: item.asset)
            let loadedDuration = try await avAsset.load(.duration)
            let secs = max(1, CMTimeGetSeconds(loadedDuration))
            duration = secs
            startSec = 0
            endSec = secs
            player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
            loading = false
        } catch {
            loading = false
            errorText = error.localizedDescription
        }
    }

    private func seek(to seconds: Double) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func exportTrim() async {
        player?.pause()
        exporting = true
        progress = 0
        do {
            let res = try await VideoProcessingService.shared.trim(
                item: item,
                startSeconds: startSec,
                endSeconds: endSec
            ) { p in
                Task { @MainActor in progress = p }
            }
            exporting = false

            switch afterBehavior {
            case .ask:
                pendingResult = res
            case .deleteOriginal:
                await finishAndDeleteOriginal(res)
            case .keepBoth:
                history.recordOptimization(
                    category: "Recorte de video",
                    count: 1,
                    savedBytes: res.savedBytes,
                    deletedOriginal: false
                )
                resultText = "Recorte guardado (\(Format.bytes(res.outputBytes)))."
            }
        } catch {
            exporting = false
            errorText = error.localizedDescription
        }
    }

    private func finishAndDeleteOriginal(_ res: VideoOperationResult) async {
        let ok = await library.delete(assets: [res.originalItem.asset])
        history.recordOptimization(
            category: "Recorte de video",
            count: 1,
            savedBytes: res.savedBytes,
            deletedOriginal: ok
        )
        if ok {
            resultText = "Ganaste \(Format.bytes(res.savedBytes)). Vaciá “Eliminados recientemente” en Fotos para liberar iCloud."
        } else {
            resultText = "Recorte guardado; el video original se conservó."
        }
    }
}
