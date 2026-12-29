import SwiftUI
import Photos

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Auto"
        case .light: return "Claro"
        case .dark: return "Oscuro"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ScreenshotAge: Int, CaseIterable, Identifiable {
    case all = 0
    case days7 = 7
    case days30 = 30
    case months3 = 90
    case months6 = 180
    case year1 = 365

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: return "Todas"
        case .days7: return "+7 días"
        case .days30: return "+30 días"
        case .months3: return "+3 meses"
        case .months6: return "+6 meses"
        case .year1: return "+1 año"
        }
    }

    var days: Int? { self == .all ? nil : rawValue }
}

enum LargeFileThreshold: Int64, CaseIterable, Identifiable {
    case mb15 = 15_728_640
    case mb30 = 31_457_280
    case mb50 = 52_428_800
    case mb100 = 104_857_600

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .mb15: return "+15 MB"
        case .mb30: return "+30 MB"
        case .mb50: return "+50 MB"
        case .mb100: return "+100 MB"
        }
    }
}

enum PhotoCompressQuality: String, CaseIterable, Identifiable {
    case balanced
    case compact
    case ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced: return "Alta"
        case .compact: return "Media"
        case .ultra: return "Máxima"
        }
    }

    var subtitle: String {
        switch self {
        case .balanced: return "Hasta 3000px · 80%"
        case .compact: return "Hasta 2200px · 68%"
        case .ultra: return "Hasta 1600px · 55%"
        }
    }

    var maxPixelSide: CGFloat {
        switch self {
        case .balanced: return 3000
        case .compact: return 2200
        case .ultra: return 1600
        }
    }

    var jpegQuality: CGFloat {
        switch self {
        case .balanced: return 0.80
        case .compact: return 0.68
        case .ultra: return 0.55
        }
    }

    var estimatedRetentionRatio: Double {
        switch self {
        case .balanced: return 0.38
        case .compact: return 0.24
        case .ultra: return 0.15
        }
    }

    func estimatedSavedBytes(from originalBytes: Int64) -> Int64 {
        guard originalBytes > 0 else { return 0 }
        return Int64((Double(originalBytes) * (1.0 - estimatedRetentionRatio)).rounded())
    }
}

enum VideoQuality: String, CaseIterable, Identifiable {
    case high
    case medium
    case max

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "Alta"
        case .medium: return "Media"
        case .max: return "Máxima"
        }
    }

    var subtitle: String {
        switch self {
        case .high: return "1080p HEVC"
        case .medium: return "720p HD"
        case .max: return "540p Compacto"
        }
    }

    var estimatedRetentionRatio: Double {
        switch self {
        case .high: return 0.55
        case .medium: return 0.35
        case .max: return 0.20
        }
    }

    func estimatedSavedBytes(from originalBytes: Int64) -> Int64 {
        guard originalBytes > 0 else { return 0 }
        return Int64((Double(originalBytes) * (1.0 - estimatedRetentionRatio)).rounded())
    }
}

enum VideoAfterCompressBehavior: String, CaseIterable, Identifiable {
    case ask
    case deleteOriginal
    case keepBoth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "Preguntar siempre"
        case .deleteOriginal: return "Borrar original"
        case .keepBoth: return "Conservar ambos"
        }
    }
}

enum MediaSource: String, CaseIterable, Identifiable {
    case screenshots = "Capturas"
    case photos = "Fotos"
    case videos = "Videos"
    case livePhotos = "Live"
    case largeFiles = "Pesados"
    case onThisDay = "Hoy"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .screenshots: return "camera.viewfinder"
        case .photos: return "photo"
        case .videos: return "video"
        case .livePhotos: return "livephoto"
        case .largeFiles: return "externaldrive.badge.exclamationmark"
        case .onThisDay: return "calendar.badge.clock"
        }
    }
}

enum SwipeSortOrder: String, CaseIterable, Identifiable {
    case newest = "Más recientes"
    case oldest = "Más antiguos"
    case largest = "Más pesados"
    case random = "Aleatorio"

    var id: String { rawValue }
}

struct MediaItem: Identifiable, Hashable {
    let asset: PHAsset
    let sizeBytes: Int64

    var id: String { asset.localIdentifier }
    var isVideo: Bool { asset.mediaType == .video }
    var isLivePhoto: Bool { asset.mediaSubtypes.contains(.photoLive) }
    var isScreenshot: Bool { asset.mediaSubtypes.contains(.photoScreenshot) }
    var isFavorite: Bool { asset.isFavorite }
    var dimensionsText: String { "\(asset.pixelWidth)×\(asset.pixelHeight)" }

    var megapixelsText: String {
        let mp = Double(asset.pixelWidth * asset.pixelHeight) / 1_000_000.0
        if mp >= 1.0 {
            return String(format: "%.1f MP", mp)
        }
        return dimensionsText
    }
}

struct MonthGroup: Identifiable, Hashable {
    let id: String
    let year: Int
    let month: Int
    let title: String
    let itemCount: Int
    let photoCount: Int
    let videoCount: Int
    let sampleAsset: PHAsset?

    static func == (lhs: MonthGroup, rhs: MonthGroup) -> Bool {
        lhs.id == rhs.id && lhs.itemCount == rhs.itemCount
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(itemCount)
    }
}

struct DeviceStorageInfo {
    let totalBytes: Int64
    let freeBytes: Int64

    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    var usedPercentInt: Int {
        Int((usedFraction * 100).rounded())
    }

    var healthTitle: String {
        if usedFraction < 0.75 { return "Saludable" }
        if usedFraction < 0.90 { return "Moderado" }
        return "Casi lleno"
    }

    var healthColor: Color {
        if usedFraction < 0.75 { return .green }
        if usedFraction < 0.90 { return .orange }
        return .red
    }
}

struct LibraryFootprint {
    var photosBytes: Int64 = 0
    var videosBytes: Int64 = 0
    var screenshotsBytes: Int64 = 0
    var livePhotosBytes: Int64 = 0
    var largeItemsCount: Int = 0
    var largeItemsBytes: Int64 = 0
    var isReady: Bool = false

    var totalMediaBytes: Int64 {
        photosBytes + videosBytes + screenshotsBytes + livePhotosBytes
    }
}

enum DuplicateKind: String, CaseIterable, Identifiable {
    case exact = "Duplicado exacto"
    case burst = "Ráfaga / Secuencia"
    case similar = "Similares"

    var id: String { rawValue }

    var badgeColor: Color {
        switch self {
        case .exact: return .red
        case .burst: return .orange
        case .similar: return .blue
        }
    }
}

enum DuplicateSelectionRule: String, CaseIterable, Identifiable {
    case bestQuality = "Conservar mejor (IA)"
    case newest = "Conservar más reciente"
    case oldest = "Conservar más antigua"

    var id: String { rawValue }
}

enum BadPhotoReason: String {
    case blurry = "Borrosa"
    case tooDark = "Muy oscura"
    case overexposed = "Sobreexpuesta"
}

struct ScoredPhoto: Identifiable, Hashable {
    let item: MediaItem
    let sharpness: Float
    let brightness: Float
    let faceScore: Float
    let hasFaces: Bool
    let totalScore: Float
    let badReason: BadPhotoReason?

    var id: String { item.id }
}

struct DuplicateGroup: Identifiable {
    let id: String
    let kind: DuplicateKind
    let items: [ScoredPhoto]
    let bestId: String

    var potentialSavedBytes: Int64 {
        items.filter { $0.id != bestId }.reduce(0) { $0 + $1.item.sizeBytes }
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    static func deviceStorage() -> DeviceStorageInfo? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else {
            return nil
        }
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let freeImportant = values.volumeAvailableCapacityForImportantUsage ?? 0
        let freeBasic = Int64(values.volumeAvailableCapacity ?? 0)
        let free = max(freeImportant, freeBasic)
        guard total > 0 else { return nil }
        return DeviceStorageInfo(totalBytes: total, freeBytes: min(total, free))
    }

    static func freeSpace() -> Int64? {
        deviceStorage()?.freeBytes
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}
