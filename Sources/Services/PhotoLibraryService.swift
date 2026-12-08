import Photos
import SwiftUI
import UIKit

@MainActor
final class PhotoLibraryService: ObservableObject {
    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var photoCount = 0
    @Published var videoCount = 0
    @Published var screenshotCount = 0

    var hasAccess: Bool { status == .authorized || status == .limited }

    func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refreshCounts()
    }

    func refreshCounts() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard hasAccess else { return }
        screenshotCount = Self.fetchAssets(for: .screenshots).count
        photoCount = Self.fetchAssets(for: .photos).count
        videoCount = PHAsset.fetchAssets(with: .video, options: nil).count
    }

    func loadScreenshots(olderThan days: Int?) async -> [MediaItem] {
        await Task.detached(priority: .userInitiated) {
            let assets = PhotoLibraryService.fetchAssets(for: .screenshots, olderThan: days)
            return assets.map { MediaItem(asset: $0, sizeBytes: PhotoLibraryService.fileSize(of: $0)) }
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

    func delete(assets: [PHAsset]) async -> Bool {
        guard !assets.isEmpty else { return true }
        let array = assets as NSArray
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(array)
            }
            refreshCounts()
            return true
        } catch {
            return false
        }
    }

    nonisolated static func fetchAssets(for source: MediaSource, olderThan days: Int? = nil) -> [PHAsset] {
        let options = PHFetchOptions()
        let screenshotFlag = PHAssetMediaSubtype.photoScreenshot.rawValue
        var predicates: [NSPredicate] = []

        switch source {
        case .screenshots:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", screenshotFlag))
        case .photos:
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) == 0", screenshotFlag))
        case .videos:
            break
        }

        if let days {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            predicates.append(NSPredicate(format: "creationDate < %@", cutoff as NSDate))
        }

        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        let result = PHAsset.fetchAssets(with: source == .videos ? .video : .image, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    nonisolated static func fileSize(of asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        let main = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto })
            ?? resources.first
        guard let main else { return 0 }
        return (main.value(forKey: "fileSize") as? Int64) ?? 0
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
            ) { image, _ in
                if !resumed {
                    resumed = true
                    continuation.resume(returning: image)
                }
            }
        }
    }
}
