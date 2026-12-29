import AVFoundation
import CoreLocation
import Photos
import UIKit

enum VideoCompressionError: LocalizedError {
    case assetUnavailable
    case exportSessionUnavailable
    case exportFailed(String)
    case notSmaller

    var errorDescription: String? {
        switch self {
        case .assetUnavailable:
            return "No se pudo cargar el video (revisá tu conexión si está en iCloud)."
        case .exportSessionUnavailable:
            return "Este formato de video no admite la compresión elegida."
        case .exportFailed(let reason):
            return reason
        case .notSmaller:
            return "El video ya está muy comprimido; no se ahorraría espacio con esta calidad."
        }
    }
}

struct VideoOperationResult: Identifiable {
    let id = UUID()
    let originalItem: MediaItem
    let originalBytes: Int64
    let outputBytes: Int64
    let savedAssetId: String?

    var savedBytes: Int64 { max(0, originalBytes - outputBytes) }
}

struct BatchVideoResult: Identifiable {
    let id = UUID()
    let successes: [VideoOperationResult]
    let skippedCount: Int

    var totalOriginalBytes: Int64 { successes.reduce(0) { $0 + $1.originalBytes } }
    var totalOutputBytes: Int64 { successes.reduce(0) { $0 + $1.outputBytes } }
    var totalSavedBytes: Int64 { successes.reduce(0) { $0 + $1.savedBytes } }
}

final class VideoProcessingService {
    static let shared = VideoProcessingService()

    func loadAVAsset(for asset: PHAsset) async throws -> AVAsset {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat

            var resumed = false
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                guard !resumed else { return }
                resumed = true
                if let avAsset {
                    continuation.resume(returning: avAsset)
                } else {
                    let err = info?[PHImageErrorKey] as? Error
                    continuation.resume(throwing: err ?? VideoCompressionError.assetUnavailable)
                }
            }
        }
    }

    func compress(
        item: MediaItem,
        quality: VideoQuality,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoOperationResult {
        let avAsset = try await loadAVAsset(for: item.asset)
        let preset = selectPreset(for: avAsset, quality: quality)

        guard let session = AVAssetExportSession(asset: avAsset, presetName: preset) else {
            throw VideoCompressionError.exportSessionUnavailable
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("limpiafotos-cmp-\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        session.outputURL = outputURL
        session.outputFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        session.shouldOptimizeForNetworkUse = true

        try await runExport(session: session, onProgress: onProgress)

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outputBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        if item.sizeBytes > 0 && outputBytes >= item.sizeBytes {
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoCompressionError.notSmaller
        }

        let savedId = try await saveVideoToLibrary(
            url: outputURL,
            creationDate: item.asset.creationDate,
            location: item.asset.location,
            isFavorite: item.asset.isFavorite
        )
        try? FileManager.default.removeItem(at: outputURL)

        return VideoOperationResult(
            originalItem: item,
            originalBytes: item.sizeBytes,
            outputBytes: outputBytes,
            savedAssetId: savedId
        )
    }

    func compressBatch(
        items: [MediaItem],
        quality: VideoQuality,
        onItemProgress: @escaping @Sendable (Int, Int, Double) -> Void
    ) async -> BatchVideoResult {
        var successes: [VideoOperationResult] = []
        var skipped = 0
        let total = items.count

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            onItemProgress(index + 1, total, 0)
            do {
                let res = try await compress(item: item, quality: quality) { p in
                    onItemProgress(index + 1, total, p)
                }
                successes.append(res)
            } catch {
                skipped += 1
            }
        }

        return BatchVideoResult(successes: successes, skippedCount: skipped)
    }

    func trim(
        item: MediaItem,
        startSeconds: Double,
        endSeconds: Double,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoOperationResult {
        let avAsset = try await loadAVAsset(for: item.asset)
        let compatible = AVAssetExportSession.exportPresets(compatibleWith: avAsset)
        let preset = compatible.contains(AVAssetExportPresetPassthrough)
            ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality

        guard let session = AVAssetExportSession(asset: avAsset, presetName: preset) else {
            throw VideoCompressionError.exportSessionUnavailable
        }

        let fileType: AVFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        let ext = fileType == .mp4 ? "mp4" : "mov"
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("limpiafotos-trim-\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: outputURL)

        let start = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
        let end = CMTime(seconds: max(startSeconds + 0.5, endSeconds), preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: start, end: end)
        session.outputURL = outputURL
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        try await runExport(session: session, onProgress: onProgress)

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outputBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let savedId = try await saveVideoToLibrary(
            url: outputURL,
            creationDate: item.asset.creationDate,
            location: item.asset.location,
            isFavorite: item.asset.isFavorite
        )
        try? FileManager.default.removeItem(at: outputURL)

        return VideoOperationResult(
            originalItem: item,
            originalBytes: item.sizeBytes,
            outputBytes: outputBytes,
            savedAssetId: savedId
        )
    }

    private func selectPreset(for avAsset: AVAsset, quality: VideoQuality) -> String {
        let compatible = AVAssetExportSession.exportPresets(compatibleWith: avAsset)
        let preferred: [String]
        switch quality {
        case .high:
            preferred = [
                AVAssetExportPresetHEVC1920x1080,
                AVAssetExportPreset1920x1080,
                AVAssetExportPresetMediumQuality
            ]
        case .medium:
            preferred = [
                AVAssetExportPreset1280x720,
                AVAssetExportPresetMediumQuality
            ]
        case .max:
            preferred = [
                AVAssetExportPreset960x540,
                AVAssetExportPresetMediumQuality,
                AVAssetExportPresetLowQuality
            ]
        }
        return preferred.first(where: { compatible.contains($0) }) ?? AVAssetExportPresetMediumQuality
    }

    private func runExport(
        session: AVAssetExportSession,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let poller = Task {
            while !Task.isCancelled {
                onProgress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
        }
        defer { poller.cancel() }

        await session.export()
        onProgress(1.0)

        switch session.status {
        case .completed:
            return
        case .cancelled:
            throw VideoCompressionError.exportFailed("Operación cancelada.")
        default:
            throw VideoCompressionError.exportFailed(
                session.error?.localizedDescription ?? "No se pudo exportar el video."
            )
        }
    }

    private func saveVideoToLibrary(
        url: URL,
        creationDate: Date?,
        location: CLLocation?,
        isFavorite: Bool
    ) async throws -> String? {
        var placeholderId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            req?.creationDate = creationDate
            req?.location = location
            req?.isFavorite = isFavorite
            placeholderId = req?.placeholderForCreatedAsset?.localIdentifier
        }
        return placeholderId
    }
}
