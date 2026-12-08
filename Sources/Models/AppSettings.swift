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

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func freeSpace() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
