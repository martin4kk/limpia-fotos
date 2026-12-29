import Foundation
import SwiftUI

struct CleaningLogEntry: Identifiable, Codable {
    let id: UUID
    let date: Date
    let category: String
    let itemsCount: Int
    let savedBytes: Int64
}

@MainActor
final class CleaningHistoryService: ObservableObject {
    static let shared = CleaningHistoryService()

    @Published private(set) var totalBytesFreed: Int64 = 0
    @Published private(set) var totalItemsCleaned: Int = 0
    @Published private(set) var totalOptimizations: Int = 0
    @Published private(set) var pendingTrashBytes: Int64 = 0
    @Published private(set) var pendingTrashCount: Int = 0
    @Published private(set) var entries: [CleaningLogEntry] = []
    @Published private(set) var reviewedMonths: Set<String> = []

    private let bytesKey = "history.totalBytesFreed"
    private let itemsKey = "history.totalItemsCleaned"
    private let optKey = "history.totalOptimizations"
    private let trashBytesKey = "history.pendingTrashBytes"
    private let trashCountKey = "history.pendingTrashCount"
    private let entriesKey = "history.entriesData"
    private let monthsKey = "history.reviewedMonths"

    init() {
        let defaults = UserDefaults.standard
        totalBytesFreed = Int64(defaults.integer(forKey: bytesKey))
        totalItemsCleaned = defaults.integer(forKey: itemsKey)
        totalOptimizations = defaults.integer(forKey: optKey)
        pendingTrashBytes = Int64(defaults.integer(forKey: trashBytesKey))
        pendingTrashCount = defaults.integer(forKey: trashCountKey)
        reviewedMonths = Set(defaults.stringArray(forKey: monthsKey) ?? [])
        if let data = defaults.data(forKey: entriesKey),
           let decoded = try? JSONDecoder().decode([CleaningLogEntry].self, from: data) {
            entries = decoded
        }
    }

    func recordDeletion(category: String, count: Int, bytes: Int64) {
        guard count > 0 || bytes > 0 else { return }
        totalBytesFreed += max(0, bytes)
        totalItemsCleaned += max(0, count)
        pendingTrashBytes += max(0, bytes)
        pendingTrashCount += max(0, count)
        appendEntry(category: category, count: count, bytes: bytes)
        persist()
    }

    func recordOptimization(category: String, count: Int, savedBytes: Int64, deletedOriginal: Bool) {
        guard count > 0 else { return }
        totalOptimizations += count
        if deletedOriginal {
            totalBytesFreed += max(0, savedBytes)
            totalItemsCleaned += count
            pendingTrashBytes += max(0, savedBytes)
            pendingTrashCount += count
        }
        appendEntry(category: category, count: count, bytes: max(0, savedBytes))
        persist()
    }

    func markTrashEmptied() {
        pendingTrashBytes = 0
        pendingTrashCount = 0
        persist()
    }

    func toggleMonthReviewed(_ monthId: String) {
        if reviewedMonths.contains(monthId) {
            reviewedMonths.remove(monthId)
        } else {
            reviewedMonths.insert(monthId)
        }
        UserDefaults.standard.set(Array(reviewedMonths), forKey: monthsKey)
    }

    func markMonthReviewed(_ monthId: String) {
        reviewedMonths.insert(monthId)
        UserDefaults.standard.set(Array(reviewedMonths), forKey: monthsKey)
    }

    func resetHistory() {
        totalBytesFreed = 0
        totalItemsCleaned = 0
        totalOptimizations = 0
        pendingTrashBytes = 0
        pendingTrashCount = 0
        entries = []
        reviewedMonths = []
        persist()
        UserDefaults.standard.removeObject(forKey: monthsKey)
    }

    private func appendEntry(category: String, count: Int, bytes: Int64) {
        let entry = CleaningLogEntry(
            id: UUID(),
            date: Date(),
            category: category,
            itemsCount: count,
            savedBytes: bytes
        )
        entries.insert(entry, at: 0)
        if entries.count > 40 {
            entries = Array(entries.prefix(40))
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(Int(totalBytesFreed), forKey: bytesKey)
        defaults.set(totalItemsCleaned, forKey: itemsKey)
        defaults.set(totalOptimizations, forKey: optKey)
        defaults.set(Int(pendingTrashBytes), forKey: trashBytesKey)
        defaults.set(pendingTrashCount, forKey: trashCountKey)
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: entriesKey)
        }
    }
}
