import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PhotoOptimizationError: LocalizedError {
    case imageUnavailable
    case notSmaller
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .imageUnavailable:
            return "No se pudo descargar la foto original (verificá iCloud)."
        case .notSmaller:
            return "La foto ya está muy optimizada; no se ahorraría espacio adicional."
        case .saveFailed:
            return "No se pudo guardar la foto optimizada en la galería."
        }
    }
}

private final class AssetSizeCache: @unchecked Sendable {
    static let shared = AssetSizeCache()
    private let lock = NSLock()
    private var storage: [String: Int64] = [:]

    func get(_ key: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func set(_ value: Int64, for key: String) {
        lock.lock()
        if storage.count > 25_000 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[key] = value
        lock.unlock()
    }
}

@MainActor
final class PhotoLibraryService: ObservableObject {
    static let shared = PhotoLibraryService()

    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var photoCount = 0
    @Published var videoCount = 0
    @Published var screenshotCount = 0
    @Published var livePhotoCount = 0
    @Published var favoriteCount = 0
    @Published var footprint = LibraryFootprint()
    @Published var isCalculatingFootprint = false

    private var footprintTask: Task<Void, Never>?

    var hasAccess: Bool { status == .authorized || status == .limited }

    func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refreshCounts()
        triggerFootprintCalculation(force: true)
    }

    func refreshCounts() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard hasAccess else { return }

        screenshotCount = Self.countAssets(for: .screenshots)
        livePhotoCount = Self.countAssets(for: .livePhotos)
        photoCount = Self.countAssets(for: .photos)
        videoCount = PHAsset.fetchAssets(with: .video, options: nil).count

        let favOptions = PHFetchOptions()
        favOptions.predicate = NSPredicate(format: "isFavorite == YES")
        favoriteCount = PHAsset.fetchAssets(with: favOptions).count

        if !footprint.isReady {
            triggerFootprintCalculation(force: false)
        }
    }

    func triggerFootprintCalculation(force: Bool) {
        guard hasAccess else { return }
        if isCalculatingFootprint && !force { return }
        footprintTask?.cancel()
        isCalculatingFootprint = true

        footprintTask = Task {
            let computed = await Task.detached(priority: .utility) {
                Self.computeFootprint()
            }.value
            if !Task.isCancelled {
                footprint = computed
                isCalculatingFootprint = false
            }
        }
    }

    func loadScreenshots(olderThan days: Int?) async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let assets = PhotoLibraryService.fetchAssets(for: .screenshots, olderThan: days)
            return assets
                .map { MediaItem(asset: $0, sizeBytes: PhotoLibraryService.fileSize(of: $0)) }
                .sorted { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        }.value
    }

    func loadVideosBySize() async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let assets = PhotoLibraryService.fetchAssets(for: .videos)
            return assets
                .map { MediaItem(asset: $0, sizeBytes: PhotoLibraryService.fileSize(of: $0)) }
                .sorted { $0.sizeBytes > $1.sizeBytes }
        }.value
    }

    func loadLivePhotosBySize() async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let assets = PhotoLibraryService.fetchAssets(for: .livePhotos)
            return assets
                .map { MediaItem(asset: $0, sizeBytes: PhotoLibraryService.fileSize(of: $0)) }
                .sorted { $0.sizeBytes > $1.sizeBytes }
        }.value
    }

    func loadLargeFiles(minBytes: Int64) async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let all = PHAsset.fetchAssets(with: options)
            var result: [MediaItem] = []
            all.enumerateObjects { asset, _, _ in
                if asset.mediaType == .video || asset.mediaType == .image {
                    let size = PhotoLibraryService.fileSize(of: asset)
                    if size >= minBytes {
                        result.append(MediaItem(asset: asset, sizeBytes: size))
                    }
                }
            }
            return result.sorted { $0.sizeBytes > $1.sizeBytes }
        }.value
    }

    func loadPhotosBySize(limit: Int = 300) async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = limit * 2
            let result = PHAsset.fetchAssets(with: .image, options: options)
            var items: [MediaItem] = []
            items.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                let size = PhotoLibraryService.fileSize(of: asset)
                items.append(MediaItem(asset: asset, sizeBytes: size))
            }
            return Array(items.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(limit))
        }.value
    }

    func loadRecentPhotos(limit: Int = 200) async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.fetchLimit = limit
            let result = PHAsset.fetchAssets(with: .image, options: options)
            var items: [MediaItem] = []
            items.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                items.append(MediaItem(asset: asset, sizeBytes: PhotoLibraryService.fileSize(of: asset)))
            }
            return items
        }.value
    }

    func loadMonthGroups() async -> [MonthGroup] {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let result = PHAsset.fetchAssets(with: options)

            var buckets: [String: (year: Int, month: Int, photos: Int, videos: Int, sample: PHAsset?)] = [:]
            let cal = Calendar.current

            result.enumerateObjects { asset, _, _ in
                guard asset.mediaType == .image || asset.mediaType == .video,
                      let date = asset.creationDate else { return }
                let comps = cal.dateComponents([.year, .month], from: date)
                guard let y = comps.year, let m = comps.month else { return }
                let key = String(format: "%04d-%02d", y, m)
                var cur = buckets[key] ?? (y, m, 0, 0, asset)
                if cur.sample == nil { cur.sample = asset }
                if asset.mediaType == .video {
                    cur.videos += 1
                } else {
                    cur.photos += 1
                }
                buckets[key] = cur
            }

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "es_AR")
            formatter.dateFormat = "LLLL yyyy"

            return buckets.map { key, val in
                var comps = DateComponents()
                comps.year = val.year
                comps.month = val.month
                comps.day = 1
                let date = cal.date(from: comps) ?? Date()
                let rawTitle = formatter.string(from: date)
                let title = rawTitle.prefix(1).uppercased() + rawTitle.dropFirst()
                return MonthGroup(
                    id: key,
                    year: val.year,
                    month: val.month,
                    title: title,
                    itemCount: val.photos + val.videos,
                    photoCount: val.photos,
                    videoCount: val.videos,
                    sampleAsset: val.sample
                )
            }
            .sorted { $0.id > $1.id }
        }.value
    }

    func loadAssetsForMonth(year: Int, month: Int) async -> [PHAsset] {
        await Task.detached(priority: .userInitiated) {
            let cal = Calendar.current
            var startComps = DateComponents()
            startComps.year = year
            startComps.month = month
            startComps.day = 1
            guard let start = cal.date(from: startComps),
                  let end = cal.date(byAdding: .month, value: 1, to: start) else {
                return []
            }
            let options = PHFetchOptions()
            options.predicate = NSPredicate(
                format: "creationDate >= %@ AND creationDate < %@",
                start as NSDate,
                end as NSDate
            )
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let result = PHAsset.fetchAssets(with: options)
            var list: [PHAsset] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                if asset.mediaType == .image || asset.mediaType == .video {
                    list.append(asset)
                }
            }
            return list
        }.value
    }

    func delete(assets: [PHAsset]) async -> Bool {
        guard !assets.isEmpty else { return true }
        let array = assets as NSArray
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(array)
            }
            refreshCounts()
            triggerFootprintCalculation(force: true)
            return true
        } catch {
            return false
        }
    }

    func toggleFavorite(asset: PHAsset) async -> Bool {
        let newState = !asset.isFavorite
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetChangeRequest(for: asset)
                req.isFavorite = newState
            }
            refreshCounts()
            return newState
        } catch {
            return asset.isFavorite
        }
    }

    func convertLivePhotoToStill(item: MediaItem) async throws -> VideoOperationResult {
        let stillData = try await Self.extractPrimaryPhotoData(for: item.asset)
        guard !stillData.isEmpty else {
            throw PhotoOptimizationError.imageUnavailable
        }

        let outputBytes = Int64(stillData.count)
        let creationDate = item.asset.creationDate
        let location = item.asset.location
        let isFav = item.asset.isFavorite

        var savedId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: stillData, options: nil)
            req.creationDate = creationDate
            req.location = location
            req.isFavorite = isFav
            savedId = req.placeholderForCreatedAsset?.localIdentifier
        }

        return VideoOperationResult(
            originalItem: item,
            originalBytes: item.sizeBytes,
            outputBytes: outputBytes,
            savedAssetId: savedId
        )
    }

    func compressPhoto(item: MediaItem, quality: PhotoCompressQuality) async throws -> VideoOperationResult {
        guard let fullImage = await ImageLoader.shared.load(
            item.asset,
            pixels: quality.maxPixelSide,
            fill: false
        ) else {
            throw PhotoOptimizationError.imageUnavailable
        }

        let compressedData = try await Task.detached(priority: .userInitiated) {
            Self.encodeCompressedPhoto(image: fullImage, maxSide: quality.maxPixelSide, quality: quality.jpegQuality)
        }.value

        guard let compressedData, !compressedData.isEmpty else {
            throw PhotoOptimizationError.saveFailed
        }

        let outputBytes = Int64(compressedData.count)
        if item.sizeBytes > 0 && outputBytes >= item.sizeBytes {
            throw PhotoOptimizationError.notSmaller
        }

        let creationDate = item.asset.creationDate
        let location = item.asset.location
        let isFav = item.asset.isFavorite

        var savedId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: compressedData, options: nil)
            req.creationDate = creationDate
            req.location = location
            req.isFavorite = isFav
            savedId = req.placeholderForCreatedAsset?.localIdentifier
        }

        return VideoOperationResult(
            originalItem: item,
            originalBytes: item.sizeBytes,
            outputBytes: outputBytes,
            savedAssetId: savedId
        )
    }

    nonisolated private static func encodeCompressedPhoto(
        image: UIImage,
        maxSide: CGFloat,
        quality: CGFloat
    ) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scale = longest > maxSide ? (maxSide / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        if let cg = resized.cgImage {
            let data = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(
                data,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) {
                let opts: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: quality
                ]
                CGImageDestinationAddImage(dest, cg, opts as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    return data as Data
                }
            }
        }
        return resized.jpegData(compressionQuality: quality)
    }

    nonisolated private static func extractPrimaryPhotoData(for asset: PHAsset) async throws -> Data {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let photoRes = resources.first(where: { $0.type == .fullSizePhoto })
            ?? resources.first(where: { $0.type == .photo }) else {
            throw PhotoOptimizationError.imageUnavailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            let buffer = NSMutableData()
            let opts = PHAssetResourceRequestOptions()
            opts.isNetworkAccessAllowed = true

            PHAssetResourceManager.default().requestData(
                for: photoRes,
                options: opts,
                dataReceivedHandler: { chunk in
                    buffer.append(chunk)
                },
                completionHandler: { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: buffer as Data)
                    }
                }
            )
        }
    }

    nonisolated private static func computeFootprint() -> LibraryFootprint {
        var fp = LibraryFootprint()
        let screenshotFlag = PHAssetMediaSubtype.photoScreenshot.rawValue
        let liveFlag = PHAssetMediaSubtype.photoLive.rawValue
        let largeThreshold: Int64 = 31_457_280 // 30 MB

        let all = PHAsset.fetchAssets(with: nil)
        all.enumerateObjects { asset, _, _ in
            if Task.isCancelled { return }
            let size = fileSize(of: asset)
            if size >= largeThreshold {
                fp.largeItemsCount += 1
                fp.largeItemsBytes += size
            }
            if asset.mediaType == .video {
                fp.videosBytes += size
            } else if asset.mediaType == .image {
                let rawSub = asset.mediaSubtypes.rawValue
                if (rawSub & screenshotFlag) != 0 {
                    fp.screenshotsBytes += size
                } else if (rawSub & liveFlag) != 0 {
                    fp.livePhotosBytes += size
                } else {
                    fp.photosBytes += size
                }
            }
        }
        fp.isReady = true
        return fp
    }

    nonisolated static func countAssets(for source: MediaSource) -> Int {
        let options = PHFetchOptions()
        let screenshotFlag = PHAssetMediaSubtype.photoScreenshot.rawValue
        let liveFlag = PHAssetMediaSubtype.photoLive.rawValue

        switch source {
        case .screenshots:
            options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", screenshotFlag)
            return PHAsset.fetchAssets(with: .image, options: options).count
        case .livePhotos:
            options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", liveFlag)
            return PHAsset.fetchAssets(with: .image, options: options).count
        case .photos:
            options.predicate = NSPredicate(format: "(mediaSubtypes & %d) == 0", screenshotFlag)
            return PHAsset.fetchAssets(with: .image, options: options).count
        case .videos:
            return PHAsset.fetchAssets(with: .video, options: nil).count
        case .largeFiles, .onThisDay:
            return 0
        }
    }

    nonisolated static func fetchAssets(for source: MediaSource, olderThan days: Int? = nil) -> [PHAsset] {
        if source == .onThisDay {
            return fetchOnThisDayAssets()
        }
        if source == .largeFiles {
            return fetchLargeAssets(minBytes: 26_214_400)
        }

        let options = PHFetchOptions()
        let screenshotFlag = PHAssetMediaSubtype.photoScreenshot.rawValue
        let liveFlag = PHAssetMediaSubtype.photoLive.rawValue
        var predicates: [NSPredicate] = []

        switch source {
        case .screenshots:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", screenshotFlag))
        case .livePhotos:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", liveFlag))
        case .photos:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) == 0", screenshotFlag))
        case .videos, .largeFiles, .onThisDay:
            break
        }

        if let days {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            predicates.append(NSPredicate(format: "creationDate < %@", cutoff as NSDate))
        }

        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let result = PHAsset.fetchAssets(with: source == .videos ? .video : .image, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    nonisolated private static func fetchOnThisDayAssets() -> [PHAsset] {
        let cal = Calendar.current
        let today = cal.dateComponents([.month, .day], from: Date())
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let all = PHAsset.fetchAssets(with: options)
        var matches: [PHAsset] = []
        all.enumerateObjects { asset, _, _ in
            guard (asset.mediaType == .image || asset.mediaType == .video),
                  let d = asset.creationDate else { return }
            let comps = cal.dateComponents([.month, .day], from: d)
            if comps.month == today.month && comps.day == today.day {
                matches.append(asset)
            }
        }
        return matches
    }

    nonisolated private static func fetchLargeAssets(minBytes: Int64) -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let all = PHAsset.fetchAssets(with: options)
        var pairs: [(PHAsset, Int64)] = []
        all.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            let s = fileSize(of: asset)
            if s >= minBytes {
                pairs.append((asset, s))
            }
        }
        return pairs.sorted { $0.1 > $1.1 }.map(\.0)
    }

    nonisolated static func fileSize(of asset: PHAsset) -> Int64 {
        let mod = Int(asset.modificationDate?.timeIntervalSince1970 ?? 0)
        let cacheKey = "\(asset.localIdentifier)#\(mod)"
        if let cached = AssetSizeCache.shared.get(cacheKey) {
            return cached
        }

        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return 0 }

        let hasEditedFull = resources.contains {
            $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }

        var total: Int64 = 0
        for res in resources {
            let include: Bool
            if hasEditedFull {
                include = (res.type == .fullSizePhoto || res.type == .fullSizeVideo || res.type == .fullSizePairedVideo)
            } else {
                include = (res.type == .photo || res.type == .video || res.type == .pairedVideo || res.type == .audio)
            }
            if include {
                total += resourceByteSize(res)
            }
        }

        if total == 0, let first = resources.first {
            total = resourceByteSize(first)
        }

        AssetSizeCache.shared.set(total, for: cacheKey)
        return total
    }

    nonisolated private static func resourceByteSize(_ resource: PHAssetResource) -> Int64 {
        let sel = NSSelectorFromString("fileSize")
        guard resource.responds(to: sel) else { return 0 }
        return (resource.value(forKey: "fileSize") as? Int64) ?? 0
    }
}

final class ImageLoader {
    static let shared = ImageLoader()
    private let manager = PHCachingImageManager()

    func load(_ asset: PHAsset, pixels: CGFloat, fill: Bool) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true

            var resumed = false
            manager.requestImage(
                for: asset,
                targetSize: CGSize(width: pixels, height: pixels),
                contentMode: fill ? .aspectFill : .aspectFit,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !isDegraded && !resumed {
                    resumed = true
                    continuation.resume(returning: image)
                } else if isDegraded && image == nil && !resumed {
                    resumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
