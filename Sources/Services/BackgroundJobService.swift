import BackgroundTasks
import Foundation
import Photos
import SwiftUI
import UIKit
import UserNotifications

enum AutoCleanDefaults {
    static let pilotEnabledKey = "autoClean.pilotEnabled"
    static let compressVideosKey = "autoClean.compressVideos"
    static let videoMinMBKey = "autoClean.videoMinMB"
    static let convertLiveKey = "autoClean.convertLive"
    static let compressPhotosKey = "autoClean.compressPhotos"
    static let photoMinMBKey = "autoClean.photoMinMB"
    static let includeDuplicatesKey = "autoClean.includeDuplicates"
    static let includeBlurryKey = "autoClean.includeBlurry"
    static let includeOldScreenshotsKey = "autoClean.includeOldScreenshots"
    static let protectFavoritesKey = "autoClean.protectFavorites"
    static let lastRunTimestampKey = "autoClean.lastRunTimestamp"
    static let lastRunSummaryKey = "autoClean.lastRunSummary"

    static func registerInitialValues() {
        UserDefaults.standard.register(defaults: [
            pilotEnabledKey: false,
            compressVideosKey: true,
            videoMinMBKey: 45,
            convertLiveKey: true,
            compressPhotosKey: true,
            photoMinMBKey: 8,
            includeDuplicatesKey: true,
            includeBlurryKey: true,
            includeOldScreenshotsKey: true,
            protectFavoritesKey: true
        ])
    }
}

final class OptimizedAssetsRegistry: @unchecked Sendable {
    static let shared = OptimizedAssetsRegistry()
    private let key = "limpiafotos.optimizedAssetIDs.v1"
    private let lock = NSLock()
    private var ids: Set<String>

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: key) ?? []
        ids = Set(saved)
    }

    func contains(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ids.contains(id)
    }

    func insert(_ newIds: [String]) {
        guard !newIds.isEmpty else { return }
        lock.lock()
        for id in newIds where !id.isEmpty {
            ids.insert(id)
        }
        if ids.count > 20_000 {
            ids = Set(ids.prefix(15_000))
        }
        let snapshot = Array(ids)
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: key)
    }

    func reset() {
        lock.lock()
        ids.removeAll()
        lock.unlock()
        UserDefaults.standard.removeObject(forKey: key)
    }
}

@MainActor
final class BackgroundJobService: ObservableObject {
    static let shared = BackgroundJobService()
    nonisolated static let bgTaskIdentifier = "com.martin.limpiafotos.autoclean"

    @Published private(set) var isRunning = false
    @Published private(set) var jobTitle = ""
    @Published private(set) var jobDetail = ""
    @Published private(set) var progress: Double = 0

    // Resultados listos para confirmar o borrar originales en 1 toque
    @Published var pendingSingleVideoResult: VideoOperationResult?
    @Published var pendingBatchVideoResult: BatchVideoResult?
    @Published var latestCompletionMessage: String?

    // Bandeja del Modo Automático (originales ya optimizados + duplicados + capturas viejas)
    @Published private(set) var autoTrashQueue: [MediaItem] = []
    @Published private(set) var autoSavedBytesAlreadyCreated: Int64 = 0

    private var currentTask: Task<Void, Never>?
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private let queuedIDsKey = "autoClean.queuedTrashAssetIDs"

    private init() {
        AutoCleanDefaults.registerInitialValues()
        restorePersistedAutoQueue()
    }

    var autoTrashBytes: Int64 {
        autoTrashQueue.reduce(0) { $0 + $1.sizeBytes }
    }

    func cancelCurrentJob() {
        currentTask?.cancel()
        currentTask = nil
        endSystemBackgroundTask()
        isRunning = false
        jobTitle = ""
        jobDetail = ""
    }

    // MARK: - BGTaskScheduler Registration & Scheduling

    nonisolated static func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: bgTaskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await BackgroundJobService.shared.handleScheduledBGTask(processingTask)
            }
        }
    }

    func scheduleNextBackgroundAutoClean() {
        guard UserDefaults.standard.bool(forKey: AutoCleanDefaults.pilotEnabledKey) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgTaskIdentifier)
            return
        }
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskIdentifier)
        req.requiresNetworkConnectivity = false
        req.requiresExternalPower = false
        req.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }

    private func handleScheduledBGTask(_ task: BGProcessingTask) async {
        scheduleNextBackgroundAutoClean()
        task.expirationHandler = {
            Task { @MainActor in
                BackgroundJobService.shared.cancelCurrentJob()
            }
        }
        _ = await runHeadlessAutoClean()
        task.setTaskCompleted(success: true)
    }

    func triggerPilotOnLaunchIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: AutoCleanDefaults.pilotEnabledKey),
              !isRunning,
              PhotoLibraryService.shared.hasAccess else { return }

        let lastRun = defaults.double(forKey: AutoCleanDefaults.lastRunTimestampKey)
        let hoursSinceLast = (Date().timeIntervalSince1970 - lastRun) / 3600.0
        guard hoursSinceLast >= 6.0 else { return }

        startAutoClean(autoAskDeleteWhenFinished: false)
    }

    // MARK: - 1. Compresión individual de video en segundo plano

    func startSingleVideoCompress(
        item: MediaItem,
        quality: VideoQuality,
        afterBehavior: VideoAfterCompressBehavior
    ) {
        guard !isRunning else { return }
        requestNotificationPermissionIfNeeded()
        isRunning = true
        jobTitle = "Comprimiendo video"
        jobDetail = "Podés minimizar la app; sigue en segundo plano"
        progress = 0

        currentTask = Task {
            beginSystemBackgroundTask(named: "LimpiaFotos.SingleVideo")
            defer {
                endSystemBackgroundTask()
                isRunning = false
                currentTask = nil
            }

            do {
                let res = try await VideoProcessingService.shared.compress(item: item, quality: quality) { p in
                    Task { @MainActor in
                        self.progress = p
                        self.jobDetail = "\(Int((p * 100).rounded()))% · Sigue activo en segundo plano"
                    }
                }
                OptimizedAssetsRegistry.shared.insert([item.id, res.savedAssetId ?? ""])

                let library = PhotoLibraryService.shared
                let history = CleaningHistoryService.shared

                if UIApplication.shared.applicationState != .active {
                    enqueueIntoAutoTrash([res.originalItem])
                    history.recordOptimization(
                        category: "Video comprimido (2º plano)",
                        count: 1,
                        savedBytes: res.savedBytes,
                        deletedOriginal: false
                    )
                    await notifyIfBackgrounded(
                        title: "Video comprimido en segundo plano",
                        body: "Ahorraste \(Format.bytes(res.savedBytes)). Tocá para borrar el original pesado."
                    )
                } else {
                    switch afterBehavior {
                    case .ask:
                        pendingSingleVideoResult = res
                    case .deleteOriginal:
                        let ok = await library.delete(assets: [res.originalItem.asset])
                        history.recordOptimization(
                            category: "Video comprimido",
                            count: 1,
                            savedBytes: res.savedBytes,
                            deletedOriginal: ok
                        )
                        latestCompletionMessage = ok
                            ? "Ganaste \(Format.bytes(res.savedBytes)). Vaciá “Eliminados” en Fotos."
                            : "Se guardó el video comprimido."
                    case .keepBoth:
                        history.recordOptimization(
                            category: "Video comprimido",
                            count: 1,
                            savedBytes: res.savedBytes,
                            deletedOriginal: false
                        )
                        latestCompletionMessage = "Copia comprimida guardada (\(Format.bytes(res.outputBytes)))."
                    }
                }
            } catch {
                latestCompletionMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 2. Compresión en lote de videos en segundo plano

    func startVideoBatch(
        items: [MediaItem],
        quality: VideoQuality,
        afterBehavior: VideoAfterCompressBehavior
    ) {
        guard !isRunning, !items.isEmpty else { return }
        requestNotificationPermissionIfNeeded()
        isRunning = true
        jobTitle = "Comprimiendo \(items.count) videos"
        jobDetail = "Preparando lote · Sigue en segundo plano"
        progress = 0

        currentTask = Task {
            beginSystemBackgroundTask(named: "LimpiaFotos.VideoBatch")
            defer {
                endSystemBackgroundTask()
                isRunning = false
                currentTask = nil
            }

            var successes: [VideoOperationResult] = []
            var skipped = 0
            let total = items.count

            for (idx, item) in items.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "LimpiaFotos.VideoBatch.\(idx)")
                do {
                    let res = try await VideoProcessingService.shared.compress(item: item, quality: quality) { p in
                        Task { @MainActor in
                            let overall = (Double(idx) + p) / Double(max(1, total))
                            self.progress = min(1.0, max(0, overall))
                            self.jobDetail = "Video \(idx + 1) de \(total) · \(Int((p * 100).rounded()))%"
                        }
                    }
                    OptimizedAssetsRegistry.shared.insert([item.id, res.savedAssetId ?? ""])
                    successes.append(res)
                } catch {
                    skipped += 1
                }
            }

            guard !successes.isEmpty else {
                latestCompletionMessage = "Esos videos ya estaban muy optimizados y no podían reducirse más."
                return
            }

            let batch = BatchVideoResult(successes: successes, skippedCount: skipped)
            let library = PhotoLibraryService.shared
            let history = CleaningHistoryService.shared

            if UIApplication.shared.applicationState != .active {
                enqueueIntoAutoTrash(successes.map(\.originalItem))
                history.recordOptimization(
                    category: "Lote de videos (2º plano)",
                    count: successes.count,
                    savedBytes: batch.totalSavedBytes,
                    deletedOriginal: false
                )
                await notifyIfBackgrounded(
                    title: "¡\(successes.count) videos comprimidos!",
                    body: "Listos para liberar \(Format.bytes(batch.totalSavedBytes)) borrando los originales en 1 toque."
                )
            } else {
                switch afterBehavior {
                case .ask:
                    pendingBatchVideoResult = batch
                case .deleteOriginal:
                    let ok = await library.delete(assets: successes.map(\.originalItem.asset))
                    history.recordOptimization(
                        category: "Lote de videos",
                        count: successes.count,
                        savedBytes: batch.totalSavedBytes,
                        deletedOriginal: ok
                    )
                    latestCompletionMessage = ok
                        ? "Comprimiste \(successes.count) videos y liberaste \(Format.bytes(batch.totalSavedBytes))."
                        : "Se guardaron \(successes.count) videos comprimidos."
                case .keepBoth:
                    history.recordOptimization(
                        category: "Lote de videos",
                        count: successes.count,
                        savedBytes: batch.totalSavedBytes,
                        deletedOriginal: false
                    )
                    latestCompletionMessage = "Se guardaron \(successes.count) videos comprimidos."
                }
            }
        }
    }

    // MARK: - 3. Conversión en lote de Live Photos en segundo plano

    func startLivePhotosBatch(items: [MediaItem], deleteOriginals: Bool) {
        guard !isRunning, !items.isEmpty else { return }
        requestNotificationPermissionIfNeeded()
        isRunning = true
        jobTitle = "Convirtiendo \(items.count) Live Photos"
        jobDetail = "Podés minimizar la app"
        progress = 0

        currentTask = Task {
            beginSystemBackgroundTask(named: "LimpiaFotos.LiveBatch")
            defer {
                endSystemBackgroundTask()
                isRunning = false
                currentTask = nil
            }

            let library = PhotoLibraryService.shared
            let history = CleaningHistoryService.shared
            var results: [VideoOperationResult] = []
            let total = items.count

            for (idx, item) in items.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "LimpiaFotos.Live.\(idx)")
                progress = Double(idx) / Double(max(1, total))
                jobDetail = "Live Photo \(idx + 1) de \(total) · Sigue en 2º plano"
                if let res = try? await library.convertLivePhotoToStill(item: item) {
                    OptimizedAssetsRegistry.shared.insert([item.id, res.savedAssetId ?? ""])
                    results.append(res)
                }
            }

            progress = 1.0
            guard !results.isEmpty else {
                latestCompletionMessage = "No se pudieron convertir las Live Photos seleccionadas."
                return
            }

            let saved = results.reduce(Int64(0)) { $0 + $1.savedBytes }

            if deleteOriginals {
                if UIApplication.shared.applicationState == .active {
                    let ok = await library.delete(assets: results.map(\.originalItem.asset))
                    history.recordOptimization(
                        category: "Live Photos a fijas",
                        count: results.count,
                        savedBytes: saved,
                        deletedOriginal: ok
                    )
                    latestCompletionMessage = ok
                        ? "Convertiste \(results.count) Live Photos y ganaste \(Format.bytes(saved))."
                        : "Fotos fijas guardadas; originales conservadas."
                } else {
                    enqueueIntoAutoTrash(results.map(\.originalItem))
                    history.recordOptimization(
                        category: "Live Photos (2º plano)",
                        count: results.count,
                        savedBytes: saved,
                        deletedOriginal: false
                    )
                    await notifyIfBackgrounded(
                        title: "¡\(results.count) Live Photos convertidas!",
                        body: "Abrí Limpia Fotos para borrar los originales y liberar \(Format.bytes(saved))."
                    )
                }
            } else {
                history.recordOptimization(
                    category: "Live Photos a fijas",
                    count: results.count,
                    savedBytes: saved,
                    deletedOriginal: false
                )
                await notifyIfBackgrounded(
                    title: "Live Photos convertidas",
                    body: "Se guardaron \(results.count) fotos fijas en tu galería."
                )
                if UIApplication.shared.applicationState == .active {
                    latestCompletionMessage = "Se guardaron \(results.count) fotos fijas en tu galería."
                }
            }
        }
    }

    // MARK: - 4. Compresión en lote de Fotos HEIC en segundo plano

    func startPhotoCompressBatch(
        items: [MediaItem],
        quality: PhotoCompressQuality,
        deleteOriginals: Bool
    ) {
        guard !isRunning, !items.isEmpty else { return }
        requestNotificationPermissionIfNeeded()
        isRunning = true
        jobTitle = "Comprimiendo \(items.count) fotos"
        jobDetail = "Optimizando en HEIC · Sigue en 2º plano"
        progress = 0

        currentTask = Task {
            beginSystemBackgroundTask(named: "LimpiaFotos.PhotoBatch")
            defer {
                endSystemBackgroundTask()
                isRunning = false
                currentTask = nil
            }

            let library = PhotoLibraryService.shared
            let history = CleaningHistoryService.shared
            var successes: [VideoOperationResult] = []
            let total = items.count

            for (idx, item) in items.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "LimpiaFotos.Photo.\(idx)")
                progress = Double(idx) / Double(max(1, total))
                jobDetail = "Foto \(idx + 1) de \(total) · Sigue en 2º plano"
                if let res = try? await library.compressPhoto(item: item, quality: quality) {
                    OptimizedAssetsRegistry.shared.insert([item.id, res.savedAssetId ?? ""])
                    successes.append(res)
                }
            }

            progress = 1.0
            guard !successes.isEmpty else {
                latestCompletionMessage = "Esas fotos ya estaban optimizadas y no podían reducirse más."
                return
            }

            let saved = successes.reduce(Int64(0)) { $0 + $1.savedBytes }
            if deleteOriginals {
                if UIApplication.shared.applicationState == .active {
                    let ok = await library.delete(assets: successes.map(\.originalItem.asset))
                    history.recordOptimization(
                        category: "Compresión de fotos",
                        count: successes.count,
                        savedBytes: saved,
                        deletedOriginal: ok
                    )
                    latestCompletionMessage = ok
                        ? "Comprimiste \(successes.count) fotos y ganaste \(Format.bytes(saved))."
                        : "Copias optimizadas guardadas."
                } else {
                    enqueueIntoAutoTrash(successes.map(\.originalItem))
                    history.recordOptimization(
                        category: "Fotos HEIC (2º plano)",
                        count: successes.count,
                        savedBytes: saved,
                        deletedOriginal: false
                    )
                    await notifyIfBackgrounded(
                        title: "¡\(successes.count) fotos optimizadas!",
                        body: "Listas para liberar \(Format.bytes(saved)) borrando las originales pesadas."
                    )
                }
            } else {
                history.recordOptimization(
                    category: "Compresión de fotos",
                    count: successes.count,
                    savedBytes: saved,
                    deletedOriginal: false
                )
                await notifyIfBackgrounded(
                    title: "Fotos comprimidas",
                    body: "Se guardaron \(successes.count) fotos optimizadas."
                )
                if UIApplication.shared.applicationState == .active {
                    latestCompletionMessage = "Se guardaron \(successes.count) copias optimizadas."
                }
            }
        }
    }

    // MARK: - 5. PILOTO AUTOMÁTICO COMPLETO (UI + Segundo Plano + Atajos iOS)

    func startAutoClean(autoAskDeleteWhenFinished: Bool = true) {
        guard !isRunning else { return }
        requestNotificationPermissionIfNeeded()
        isRunning = true
        jobTitle = "Piloto Automático activo"
        jobDetail = "Analizando y optimizando tu galería…"
        progress = 0.02

        currentTask = Task {
            beginSystemBackgroundTask(named: "LimpiaFotos.AutoClean")
            defer {
                endSystemBackgroundTask()
                isRunning = false
                currentTask = nil
            }

            let summary = await executeAutoCleanPipeline(
                autoDeleteIfForeground: autoAskDeleteWhenFinished
            )

            if UIApplication.shared.applicationState != .active {
                await notifyIfBackgrounded(
                    title: "Piloto Automático finalizado",
                    body: summary
                )
            } else if autoAskDeleteWhenFinished && autoTrashQueue.isEmpty {
                latestCompletionMessage = summary
            }
        }
    }

    func runHeadlessAutoClean() async -> String {
        guard PhotoLibraryService.shared.hasAccess else {
            return "Limpia Fotos necesita permiso de acceso a Fotos."
        }
        if isRunning {
            return "Ya hay una limpieza automática ejecutándose en segundo plano."
        }
        isRunning = true
        jobTitle = "Piloto Automático (Atajo)"
        progress = 0.05
        beginSystemBackgroundTask(named: "LimpiaFotos.ShortcutAutoClean")
        defer {
            endSystemBackgroundTask()
            isRunning = false
        }
        let summary = await executeAutoCleanPipeline(autoDeleteIfForeground: false)
        await notifyIfBackgrounded(title: "Limpieza Automática lista", body: summary)
        return summary
    }

    private func executeAutoCleanPipeline(autoDeleteIfForeground: Bool) async -> String {
        let defaults = UserDefaults.standard
        let doVideos = defaults.bool(forKey: AutoCleanDefaults.compressVideosKey)
        let minVideoBytes = Int64(max(15, defaults.integer(forKey: AutoCleanDefaults.videoMinMBKey))) * 1_048_576
        let doLive = defaults.bool(forKey: AutoCleanDefaults.convertLiveKey)
        let doPhotos = defaults.bool(forKey: AutoCleanDefaults.compressPhotosKey)
        let minPhotoBytes = Int64(max(4, defaults.integer(forKey: AutoCleanDefaults.photoMinMBKey))) * 1_048_576
        let doDuplicates = defaults.bool(forKey: AutoCleanDefaults.includeDuplicatesKey)
        let doBlurry = defaults.bool(forKey: AutoCleanDefaults.includeBlurryKey)
        let doScreenshots = defaults.bool(forKey: AutoCleanDefaults.includeOldScreenshotsKey)
        let protectFavs = defaults.bool(forKey: AutoCleanDefaults.protectFavoritesKey)

        let videoQualRaw = defaults.string(forKey: "videoQuality") ?? VideoQuality.medium.rawValue
        let videoQuality = VideoQuality(rawValue: videoQualRaw) ?? .medium

        let library = PhotoLibraryService.shared
        let analyzer = DuplicateAnalyzerService.shared
        let history = CleaningHistoryService.shared

        var toTrash: [MediaItem] = []
        var totalCreatedSavings: Int64 = 0
        var optimizedVideosCount = 0
        var optimizedLiveCount = 0
        var optimizedPhotosCount = 0

        // Paso 1: Videos pesados (máx 6 por corrida automática para mantener fluidez y batería)
        if doVideos && !Task.isCancelled {
            jobDetail = "Buscando videos pesados para comprimir…"
            progress = 0.08
            let allVideos = await library.loadVideosBySize()
            let candidateVideos = allVideos.filter { item in
                item.sizeBytes >= minVideoBytes
                    && (!protectFavs || !item.isFavorite)
                    && !OptimizedAssetsRegistry.shared.contains(item.id)
            }
            let batchVideos = Array(candidateVideos.prefix(6))
            for (i, v) in batchVideos.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "AutoClean.Video.\(i)")
                jobDetail = "Comprimiendo video pesado \(i + 1) de \(batchVideos.count)…"
                if let res = try? await VideoProcessingService.shared.compress(item: v, quality: videoQuality, onProgress: { p in
                    Task { @MainActor in
                        self.progress = 0.08 + (Double(i) + p) / Double(max(1, batchVideos.count)) * 0.27
                    }
                }) {
                    OptimizedAssetsRegistry.shared.insert([v.id, res.savedAssetId ?? ""])
                    toTrash.append(res.originalItem)
                    totalCreatedSavings += res.savedBytes
                    optimizedVideosCount += 1
                } else {
                    OptimizedAssetsRegistry.shared.insert([v.id])
                }
            }
        }

        // Paso 2: Live Photos -> Fotos Fijas (máx 25 por corrida)
        if doLive && !Task.isCancelled {
            progress = 0.38
            jobDetail = "Optimizando Live Photos a fotos fijas…"
            let allLive = await library.loadLivePhotosBySize()
            let candidateLive = allLive.filter { item in
                item.sizeBytes >= 3_145_728
                    && (!protectFavs || !item.isFavorite)
                    && !OptimizedAssetsRegistry.shared.contains(item.id)
            }
            let batchLive = Array(candidateLive.prefix(25))
            for (i, lp) in batchLive.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "AutoClean.Live.\(i)")
                progress = 0.38 + Double(i + 1) / Double(max(1, batchLive.count)) * 0.20
                jobDetail = "Convirtiendo Live Photo \(i + 1) de \(batchLive.count)…"
                if let res = try? await library.convertLivePhotoToStill(item: lp) {
                    OptimizedAssetsRegistry.shared.insert([lp.id, res.savedAssetId ?? ""])
                    toTrash.append(res.originalItem)
                    totalCreatedSavings += res.savedBytes
                    optimizedLiveCount += 1
                } else {
                    OptimizedAssetsRegistry.shared.insert([lp.id])
                }
            }
        }

        // Paso 3: Fotos gigantes -> HEIC (máx 20 por corrida)
        if doPhotos && !Task.isCancelled {
            progress = 0.60
            jobDetail = "Comprimiendo fotos gigantes en HEIC…"
            let heavyPhotos = await library.loadPhotosBySize(limit: 120)
            let candidatePhotos = heavyPhotos.filter { item in
                !item.isLivePhoto
                    && !item.isScreenshot
                    && item.sizeBytes >= minPhotoBytes
                    && (!protectFavs || !item.isFavorite)
                    && !OptimizedAssetsRegistry.shared.contains(item.id)
            }
            let batchPhotos = Array(candidatePhotos.prefix(20))
            for (i, ph) in batchPhotos.enumerated() {
                if Task.isCancelled { break }
                renewSystemBackgroundTaskIfNeeded(named: "AutoClean.Photo.\(i)")
                progress = 0.60 + Double(i + 1) / Double(max(1, batchPhotos.count)) * 0.15
                jobDetail = "Optimizando foto pesada \(i + 1) de \(batchPhotos.count)…"
                if let res = try? await library.compressPhoto(item: ph, quality: .balanced) {
                    OptimizedAssetsRegistry.shared.insert([ph.id, res.savedAssetId ?? ""])
                    toTrash.append(res.originalItem)
                    totalCreatedSavings += res.savedBytes
                    optimizedPhotosCount += 1
                } else {
                    OptimizedAssetsRegistry.shared.insert([ph.id])
                }
            }
        }

        // Paso 4: Capturas antiguas (+30 días)
        if doScreenshots && !Task.isCancelled {
            progress = 0.78
            jobDetail = "Detectando capturas viejas (+30 días)…"
            let oldShots = await library.loadScreenshots(olderThan: 30)
            let filteredShots = oldShots.filter { !protectFavs || !$0.isFavorite }
            toTrash.append(contentsOf: filteredShots)
        }

        // Paso 5: Duplicados exactos y fotos borrosas con IA
        if (doDuplicates || doBlurry) && !Task.isCancelled {
            progress = 0.84
            jobDetail = "Analizando duplicados y fotos borrosas con IA…"
            renewSystemBackgroundTaskIfNeeded(named: "AutoClean.IAScan")
            await analyzer.runScanAwaitable()

            if doDuplicates {
                for group in analyzer.groups where group.kind == .exact || group.kind == .burst {
                    for sp in group.items where sp.id != group.bestId {
                        if !protectFavs || !sp.item.isFavorite {
                            toTrash.append(sp.item)
                        }
                    }
                }
            }
            if doBlurry {
                for bp in analyzer.badPhotos {
                    if !protectFavs || !bp.item.isFavorite {
                        toTrash.append(bp.item)
                    }
                }
            }
        }

        progress = 1.0
        enqueueIntoAutoTrash(toTrash)
        autoSavedBytesAlreadyCreated += totalCreatedSavings

        let totalOptimizationsDone = optimizedVideosCount + optimizedLiveCount + optimizedPhotosCount
        if totalOptimizationsDone > 0 {
            history.recordOptimization(
                category: "Piloto Automático",
                count: totalOptimizationsDone,
                savedBytes: totalCreatedSavings,
                deletedOriginal: false
            )
        }

        // Si la app está abierta en pantalla y el usuario pidió limpieza directa, pedir el único permiso de borrado de iOS ahora
        var deletedImmediatelyBytes: Int64 = 0
        var deletedImmediatelyCount = 0
        if autoDeleteIfForeground && UIApplication.shared.applicationState == .active && !autoTrashQueue.isEmpty {
            jobDetail = "Confirmando liberación de espacio…"
            let snapshot = autoTrashQueue
            let bytes = autoTrashBytes
            let ok = await library.delete(assets: snapshot.map(\.asset))
            if ok {
                deletedImmediatelyBytes = bytes
                deletedImmediatelyCount = snapshot.count
                history.recordDeletion(category: "Piloto Automático", count: snapshot.count, bytes: bytes)
                analyzer.removeDeleted(ids: Set(snapshot.map(\.id)))
                clearAutoTrashQueue()
            }
        }

        let summary: String
        if deletedImmediatelyCount > 0 {
            summary = "Se limpiaron automáticamente \(deletedImmediatelyCount) archivos y liberaste \(Format.bytes(deletedImmediatelyBytes))."
        } else if !autoTrashQueue.isEmpty {
            summary = "Listos \(autoTrashQueue.count) archivos (\(Format.bytes(autoTrashBytes))) en la Bandeja Automática para vaciar en 1 toque."
        } else if totalOptimizationsDone > 0 {
            summary = "Se optimizaron \(totalOptimizationsDone) archivos ahorrando \(Format.bytes(totalCreatedSavings))."
        } else {
            summary = "Tu galería ya está limpia y optimizada al máximo."
        }

        defaults.set(Date().timeIntervalSince1970, forKey: AutoCleanDefaults.lastRunTimestampKey)
        defaults.set(summary, forKey: AutoCleanDefaults.lastRunSummaryKey)
        scheduleNextBackgroundAutoClean()
        return summary
    }

    // MARK: - Gestión de la Bandeja Automática

    func emptyAutoTrashNow() async -> Bool {
        guard !autoTrashQueue.isEmpty else { return true }
        let snapshot = autoTrashQueue
        let bytes = autoTrashBytes
        let ok = await PhotoLibraryService.shared.delete(assets: snapshot.map(\.asset))
        if ok {
            CleaningHistoryService.shared.recordDeletion(
                category: "Bandeja Automática",
                count: snapshot.count,
                bytes: bytes
            )
            DuplicateAnalyzerService.shared.removeDeleted(ids: Set(snapshot.map(\.id)))
            clearAutoTrashQueue()
            latestCompletionMessage = "¡Liberaste \(Format.bytes(bytes)) de una sola vez! Vaciá “Eliminados” en Fotos para completar."
        }
        return ok
    }

    func removeItemFromAutoTrash(_ id: String) {
        autoTrashQueue.removeAll { $0.id == id }
        persistAutoQueue()
    }

    func clearAutoTrashQueue() {
        autoTrashQueue.removeAll()
        autoSavedBytesAlreadyCreated = 0
        UserDefaults.standard.removeObject(forKey: queuedIDsKey)
    }

    private func enqueueIntoAutoTrash(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        var existing = Set(autoTrashQueue.map(\.id))
        for item in items where !existing.contains(item.id) {
            existing.insert(item.id)
            autoTrashQueue.append(item)
        }
        persistAutoQueue()
    }

    private func persistAutoQueue() {
        let ids = autoTrashQueue.map(\.id)
        UserDefaults.standard.set(ids, forKey: queuedIDsKey)
    }

    private func restorePersistedAutoQueue() {
        let ids = UserDefaults.standard.stringArray(forKey: queuedIDsKey) ?? []
        guard !ids.isEmpty else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return }

        Task {
            let loaded = await Task.detached(priority: .utility) {
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                var list: [MediaItem] = []
                fetched.enumerateObjects { asset, _, _ in
                    list.append(MediaItem(asset: asset, sizeBytes: PhotoLibraryService.fileSize(of: asset)))
                }
                return list
            }.value
            self.autoTrashQueue = loaded
        }
    }

    // MARK: - Helpers de Segundo Plano y Notificaciones

    private func beginSystemBackgroundTask(named name: String) {
        endSystemBackgroundTask()
        bgTaskId = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.scheduleNextBackgroundAutoClean()
                self?.endSystemBackgroundTask()
            }
        }
    }

    private func renewSystemBackgroundTaskIfNeeded(named name: String) {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        if bgTaskId == .invalid || remaining < 25 {
            beginSystemBackgroundTask(named: name)
        }
    }

    private func endSystemBackgroundTask() {
        if bgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
    }

    func requestNotificationPermissionIfNeeded() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    func notifyIfBackgrounded(title: String, body: String) async {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(
            identifier: "limpiafotos.bg.\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        try? await UNUserNotificationCenter.current().add(req)
    }
}
