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
    case days30 = 30
    case months3 = 90
    case months6 = 180
    case year1 = 365

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: return "Todas"
        case .days30: return "+30 días"
        case .months3: return "+3 meses"
        case .months6: return "+6 meses"
        case .year1: return "+1 año"
        }
    }

    var days: Int? { self == .all ? nil : rawValue }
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
        case .medium: return "720p"
        case .max: return "Compacto"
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

    var id: String { rawValue }
}

struct MediaItem: Identifiable, Hashable {
    let asset: PHAsset
    let sizeBytes: Int64

    var id: String { asset.localIdentifier }
}

enum DuplicateKind: String {
    case exact = "Duplicado exacto"
    case similar = "Similares"
}

struct ScoredPhoto: Identifiable, Hashable {
    let item: MediaItem
    let sharpness: Float
    let faceScore: Float
    let hasFaces: Bool
    let totalScore: Float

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

    static func freeSpace() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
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
