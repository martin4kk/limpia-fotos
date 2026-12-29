import CryptoKit
import Photos
import UIKit
import UserNotifications
import Vision

private struct CachedPhotoMetrics: Codable {
    let modifiedTimestamp: TimeInterval
    let sizeBytes: Int64
    let pixelWidth: Int
    let pixelHeight: Int
    let sharpness: Float
    let brightness: Float
    let faceScore: Float
    let hasFaces: Bool
    let featurePrintData: Data?
}

@MainActor
final class DuplicateAnalyzerService: ObservableObject {
    static let shared = DuplicateAnalyzerService()

    @Published var isScanning = false
    @Published var scannedCount = 0
    @Published var totalCount = 0
    @Published var statusLabel = ""
    @Published var groups: [DuplicateGroup] = []
    @Published var badPhotos: [ScoredPhoto] = []
    @Published var lastScanDate: Date?

    private var scanTask: Task<Void, Never>?
    private var scanBgTaskId: UIBackgroundTaskIdentifier = .invalid

    nonisolated private static var cacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("limpiafotos-analysis-v2.json")
    }

    var totalPotentialSavedBytes: Int64 {
        groups.reduce(0) { $0 + $1.potentialSavedBytes }
    }

    var totalBadPhotosBytes: Int64 {
        badPhotos.reduce(0) { $0 + $1.item.sizeBytes }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        endScanBackgroundTask()
        isScanning = false
    }

    func clearCache() {
        try? FileManager.default.removeItem(at: Self.cacheURL)
        groups = []
        badPhotos = []
        scannedCount = 0
        totalCount = 0
        lastScanDate = nil
    }

    func startScan() {
        guard !isScanning else { return }
        BackgroundJobService.shared.requestNotificationPermissionIfNeeded()
        isScanning = true
        scannedCount = 0
        statusLabel = "Cargando galería…"

        scanTask = Task {
            beginScanBackgroundTask()
            await performScan()
            endScanBackgroundTask()
            isScanning = false
            scanTask = nil
            if UIApplication.shared.applicationState != .active {
                let totalSaved = Format.bytes(totalPotentialSavedBytes + totalBadPhotosBytes)
                await BackgroundJobService.shared.notifyIfBackgrounded(
                    title: "Escaneo IA completado",
                    body: "Se detectaron \(groups.count) grupos y \(badPhotos.count) borrosas (\(totalSaved) recuperables)."
                )
            }
        }
    }

    func runScanAwaitable() async {
        if isScanning {
            await scanTask?.value
            return
        }
        isScanning = true
        scannedCount = 0
        statusLabel = "Analizando galería con IA…"
        await performScan()
        isScanning = false
    }

    private func beginScanBackgroundTask() {
        endScanBackgroundTask()
        scanBgTaskId = UIApplication.shared.beginBackgroundTask(withName: "LimpiaFotos.IAScan") { [weak self] in
            Task { @MainActor in
                self?.endScanBackgroundTask()
            }
        }
    }

    private func endScanBackgroundTask() {
        if scanBgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(scanBgTaskId)
            scanBgTaskId = .invalid
        }
    }

    func removeDeleted(ids: Set<String>) {
        groups = groups.compactMap { group in
            let remaining = group.items.filter { !ids.contains($0.id) }
            guard remaining.count >= 2 else { return nil }
            let best = remaining.max(by: { $0.totalScore < $1.totalScore })?.id ?? remaining[0].id
            return DuplicateGroup(id: group.id, kind: group.kind, items: remaining, bestId: best)
        }
        badPhotos.removeAll { ids.contains($0.id) }
    }

    private func performScan() async {
        let assets = await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.fetchAssets(for: .photos)
        }.value

        totalCount = assets.count
        guard !assets.isEmpty else {
            groups = []
            badPhotos = []
            statusLabel = ""
            return
        }

        var cache = await Task.detached(priority: .utility) {
            Self.loadCache()
        }.value

        var metricsMap: [String: CachedPhotoMetrics] = [:]
        metricsMap.reserveCapacity(assets.count)

        let manager = PHImageManager.default()
        var dirtyCount = 0

        for (index, asset) in assets.enumerated() {
            if Task.isCancelled { return }

            let id = asset.localIdentifier
            let mod = asset.modificationDate?.timeIntervalSince1970 ?? 0

            if let cached = cache[id], abs(cached.modifiedTimestamp - mod) < 1.0 {
                metricsMap[id] = cached
            } else {
                let computed = await Task.detached(priority: .userInitiated) {
                    Self.analyze(asset: asset, manager: manager, modified: mod)
                }.value
                metricsMap[id] = computed
                cache[id] = computed
                dirtyCount += 1
            }

            if index % 20 == 0 || index == assets.count - 1 {
                scannedCount = index + 1
                statusLabel = "Analizando \(index + 1) de \(assets.count)…"
                if dirtyCount >= 150 {
                    let snapshot = cache
                    Task.detached(priority: .utility) { Self.saveCache(snapshot) }
                    dirtyCount = 0
                }
            }
        }

        if dirtyCount > 0 {
            let validIds = Set(assets.map(\.localIdentifier))
            let pruned = cache.filter { validIds.contains($0.key) }
            Task.detached(priority: .utility) { Self.saveCache(pruned) }
        }

        if Task.isCancelled { return }
        statusLabel = "Detectando duplicados, ráfagas y fotos borrosas…"

        let finalMetrics = metricsMap
        let (resultGroups, detectedBad) = await Task.detached(priority: .userInitiated) {
            let grp = await Self.buildGroups(assets: assets, metrics: finalMetrics)
            let bad = Self.detectBadPhotos(assets: assets, metrics: finalMetrics)
            return (grp, bad)
        }.value

        if !Task.isCancelled {
            groups = resultGroups
            badPhotos = detectedBad
            lastScanDate = Date()
            statusLabel = ""
        }
    }

    nonisolated private static func loadCache() -> [String: CachedPhotoMetrics] {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: CachedPhotoMetrics].self, from: data) else {
            return [:]
        }
        return decoded
    }

    nonisolated private static func saveCache(_ cache: [String: CachedPhotoMetrics]) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    nonisolated private static func analyze(
        asset: PHAsset,
        manager: PHImageManager,
        modified: TimeInterval
    ) -> CachedPhotoMetrics {
        let size = PhotoLibraryService.fileSize(of: asset)
        let cgImage = loadSyncCGImage(asset: asset, manager: manager, maxSide: 256)

        guard let cgImage else {
            return CachedPhotoMetrics(
                modifiedTimestamp: modified,
                sizeBytes: size,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                sharpness: 50,
                brightness: 0.5,
                faceScore: 0,
                hasFaces: false,
                featurePrintData: nil
            )
        }

        let (sharpness, brightness) = computeImageQuality(cgImage)
        let (faceScore, hasFaces, featureData) = runVisionRequests(cgImage: cgImage)

        return CachedPhotoMetrics(
            modifiedTimestamp: modified,
            sizeBytes: size,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            sharpness: sharpness,
            brightness: brightness,
            faceScore: faceScore,
            hasFaces: hasFaces,
            featurePrintData: featureData
        )
    }

    nonisolated private static func loadSyncCGImage(
        asset: PHAsset,
        manager: PHImageManager,
        maxSide: CGFloat
    ) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var resultImage: UIImage?
        manager.requestImage(
            for: asset,
            targetSize: CGSize(width: maxSide, height: maxSide),
            contentMode: .aspectFit,
            options: options
        ) { img, _ in
            resultImage = img
        }
        return resultImage?.cgImage
    }

    nonisolated private static func runVisionRequests(cgImage: CGImage) -> (Float, Bool, Data?) {
        let featureRequest = VNGenerateImageFeaturePrintRequest()
        featureRequest.revision = VNGenerateImageFeaturePrintRequestRevision1

        let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        try? handler.perform([featureRequest, faceQualityRequest])

        var featureData: Data?
        if let obs = featureRequest.results?.first as? VNFeaturePrintObservation {
            featureData = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
        }

        var hasFaces = false
        var faceScore: Float = 0
        if let faces = faceQualityRequest.results, !faces.isEmpty {
            hasFaces = true
            let qualities = faces.compactMap(\.faceCaptureQuality)
            if !qualities.isEmpty {
                faceScore = qualities.reduce(0, +) / Float(qualities.count)
            } else {
                faceScore = 0.45
            }
        }

        return (faceScore, hasFaces, featureData)
    }

    nonisolated private static func computeImageQuality(_ cgImage: CGImage) -> (Float, Float) {
        let w = min(cgImage.width, 160)
        let h = min(cgImage.height, 160)
        guard w > 4, h > 4 else { return (0, 0.5) }

        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return (0, 0.5)
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var lapSum: Double = 0
        var lapCount: Double = 0
        var lumSum: Double = 0

        for i in 0..<(w * h) {
            lumSum += Double(pixels[i])
        }

        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let c = Int(pixels[row + x])
                let lap = abs(
                    4 * c
                    - Int(pixels[row + x - 1])
                    - Int(pixels[row + x + 1])
                    - Int(pixels[row - w + x])
                    - Int(pixels[row + w + x])
                )
                lapSum += Double(lap * lap)
                lapCount += 1
            }
        }

        let sharpness = lapCount > 0 ? Float(lapSum / lapCount) : 0
        let brightness = Float(lumSum / Double(max(1, w * h * 255)))
        return (sharpness, brightness)
    }

    nonisolated private static func detectBadPhotos(
        assets: [PHAsset],
        metrics: [String: CachedPhotoMetrics]
    ) -> [ScoredPhoto] {
        var flagged: [ScoredPhoto] = []

        for asset in assets where !asset.isFavorite {
            guard let m = metrics[asset.localIdentifier],
                  m.pixelWidth >= 500,
                  m.pixelHeight >= 500 else { continue }

            var reason: BadPhotoReason?
            if m.brightness < 0.085 && m.sharpness < 90 {
                reason = .tooDark
            } else if m.brightness > 0.955 && m.sharpness < 90 {
                reason = .overexposed
            } else if m.sharpness > 0 && m.sharpness < 36 {
                reason = .blurry
            }

            if let reason {
                flagged.append(
                    ScoredPhoto(
                        item: MediaItem(asset: asset, sizeBytes: m.sizeBytes),
                        sharpness: m.sharpness,
                        brightness: m.brightness,
                        faceScore: m.faceScore,
                        hasFaces: m.hasFaces,
                        totalScore: m.sharpness,
                        badReason: reason
                    )
                )
            }
        }

        return flagged.sorted { $0.sharpness < $1.sharpness }
    }

    nonisolated private static func buildGroups(
        assets: [PHAsset],
        metrics: [String: CachedPhotoMetrics]
    ) async -> [DuplicateGroup] {
        var result: [DuplicateGroup] = []
        var usedIds = Set<String>()

        // 1) Duplicados exactos (dimensiones + tamaño + SHA256)
        var sizeBuckets: [String: [PHAsset]] = [:]
        for asset in assets {
            guard let m = metrics[asset.localIdentifier], m.sizeBytes > 0 else { continue }
            let key = "\(m.pixelWidth)x\(m.pixelHeight)-\(m.sizeBytes)"
            sizeBuckets[key, default: []].append(asset)
        }

        for (_, bucket) in sizeBuckets where bucket.count >= 2 {
            var hashBuckets: [String: [PHAsset]] = [:]
            for asset in bucket {
                if let hash = await sha256(of: asset) {
                    hashBuckets[hash, default: []].append(asset)
                }
            }
            for (hash, exactAssets) in hashBuckets where exactAssets.count >= 2 {
                let scored = scoreGroup(assets: exactAssets, metrics: metrics)
                let bestId = scored.max(by: { $0.totalScore < $1.totalScore })?.id ?? scored[0].id
                result.append(DuplicateGroup(id: "exact-\(hash.prefix(10))", kind: .exact, items: scored, bestId: bestId))
                for a in exactAssets { usedIds.insert(a.localIdentifier) }
            }
        }

        // 2) Ráfagas y similares (ordenados cronológicamente para ventana temporal precisa)
        let remaining = assets
            .filter { !usedIds.contains($0.localIdentifier) }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }

        var prints: [String: VNFeaturePrintObservation] = [:]
        for asset in remaining {
            if let data = metrics[asset.localIdentifier]?.featurePrintData,
               let obs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data) {
                prints[asset.localIdentifier] = obs
            }
        }

        let count = remaining.count
        var parent = Array(0..<count)
        func find(_ x: Int) -> Int {
            var i = x
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func unite(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        let maxWindow = 30
        let maxTimeGap: TimeInterval = 24 * 3600
        let similarityThreshold: Float = 0.54

        for i in 0..<count {
            let assetA = remaining[i]
            guard let obsA = prints[assetA.localIdentifier] else { continue }
            let dateA = assetA.creationDate

            let limit = min(count, i + maxWindow)
            if i + 1 < limit {
                for j in (i + 1)..<limit {
                    let assetB = remaining[j]
                    if let dA = dateA, let dB = assetB.creationDate,
                       abs(dB.timeIntervalSince(dA)) > maxTimeGap {
                        break
                    }
                    guard let obsB = prints[assetB.localIdentifier] else { continue }
                    var dist: Float = 99
                    try? obsA.computeDistance(&dist, to: obsB)
                    if dist < similarityThreshold {
                        unite(i, j)
                    }
                }
            }
        }

        var clusters: [Int: [PHAsset]] = [:]
        for i in 0..<count {
            clusters[find(i), default: []].append(remaining[i])
        }

        for (_, cluster) in clusters where cluster.count >= 2 {
            let scored = scoreGroup(assets: cluster, metrics: metrics)
            let bestId = scored.max(by: { $0.totalScore < $1.totalScore })?.id ?? scored[0].id

            let dates = cluster.compactMap(\.creationDate).sorted()
            let isBurst: Bool
            if let first = dates.first, let last = dates.last {
                let avgGap = last.timeIntervalSince(first) / Double(max(1, cluster.count - 1))
                isBurst = avgGap <= 3.0
            } else {
                isBurst = false
            }

            result.append(
                DuplicateGroup(
                    id: "\(isBurst ? "burst" : "sim")-\(bestId)",
                    kind: isBurst ? .burst : .similar,
                    items: scored,
                    bestId: bestId
                )
            )
        }

        return result.sorted { $0.potentialSavedBytes > $1.potentialSavedBytes }
    }

    nonisolated private static func scoreGroup(
        assets: [PHAsset],
        metrics: [String: CachedPhotoMetrics]
    ) -> [ScoredPhoto] {
        let maxSharp = max(1.0, assets.compactMap { metrics[$0.localIdentifier]?.sharpness }.max() ?? 1.0)
        let maxPixels = max(1.0, assets.map { Float($0.pixelWidth * $0.pixelHeight) }.max() ?? 1.0)
        let groupHasFaces = assets.contains { metrics[$0.localIdentifier]?.hasFaces == true }

        return assets.map { asset in
            let m = metrics[asset.localIdentifier]
            let sharp = m?.sharpness ?? 0
            let bright = m?.brightness ?? 0.5
            let face = m?.faceScore ?? 0
            let hasFaces = m?.hasFaces ?? false
            let sharpNorm = sharp / maxSharp
            let resNorm = Float(asset.pixelWidth * asset.pixelHeight) / maxPixels
            let favBonus: Float = asset.isFavorite ? 0.50 : 0.0

            let baseScore: Float
            if groupHasFaces {
                baseScore = (hasFaces ? face : 0) * 0.55 + sharpNorm * 0.35 + resNorm * 0.10
            } else {
                baseScore = sharpNorm * 0.80 + resNorm * 0.20
            }

            return ScoredPhoto(
                item: MediaItem(asset: asset, sizeBytes: m?.sizeBytes ?? 0),
                sharpness: sharp,
                brightness: bright,
                faceScore: face,
                hasFaces: hasFaces,
                totalScore: baseScore + favBonus,
                badReason: nil
            )
        }
        .sorted { $0.totalScore > $1.totalScore }
    }

    nonisolated private static func sha256(of asset: PHAsset) async -> String? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let main = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto })
            ?? resources.first else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            var hasher = SHA256()
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false

            PHAssetResourceManager.default().requestData(
                for: main,
                options: options,
                dataReceivedHandler: { chunk in
                    hasher.update(data: chunk)
                },
                completionHandler: { error in
                    if error != nil {
                        continuation.resume(returning: nil)
                    } else {
                        let digest = hasher.finalize()
                        let hex = digest.map { String(format: "%02x", $0) }.joined()
                        continuation.resume(returning: hex)
                    }
                }
            )
        }
    }
}
