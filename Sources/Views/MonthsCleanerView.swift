import Photos
import SwiftUI

struct MonthsCleanerView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var history: CleaningHistoryService

    @State private var months: [MonthGroup] = []
    @State private var loading = false

    var body: some View {
        Group {
            if loading {
                ProgressView("Agrupando tu galería por meses…")
            } else if months.isEmpty {
                ContentUnavailableView(
                    "Galería vacía",
                    systemImage: "calendar",
                    description: Text("No se encontraron fotos ni videos.")
                )
            } else {
                List {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Progreso mensual")
                                    .font(.subheadline.bold())
                                Text("\(history.reviewedMonths.count) de \(months.count) meses revisados")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            ProgressView(
                                value: Double(min(months.count, history.reviewedMonths.count)),
                                total: Double(max(1, months.count))
                            )
                            .frame(width: 90)
                            .tint(.green)
                        }
                    }

                    Section("Elegí un mes para limpiar en modo Swipe") {
                        ForEach(months) { group in
                            NavigationLink {
                                MonthSwipeDetailView(group: group)
                            } label: {
                                monthRow(group)
                            }
                            .swipeActions(edge: .trailing) {
                                let done = history.reviewedMonths.contains(group.id)
                                Button {
                                    history.toggleMonthReviewed(group.id)
                                } label: {
                                    Label(
                                        done ? "Pendiente" : "Revisado",
                                        systemImage: done ? "arrow.uturn.backward" : "checkmark.circle"
                                    )
                                }
                                .tint(done ? .orange : .green)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Limpiar por meses")
        .task { await load() }
    }

    private func monthRow(_ group: MonthGroup) -> some View {
        let isReviewed = history.reviewedMonths.contains(group.id)
        return HStack(spacing: 12) {
            if let sample = group.sampleAsset {
                AssetThumbnail(asset: sample, pixels: 200)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: 56, height: 56)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(group.title)
                    .font(.headline)
                Text("\(group.photoCount) fotos · \(group.videoCount) videos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isReviewed {
                Label("Listo", systemImage: "checkmark.seal.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            } else {
                Text("\(group.itemCount)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard library.hasAccess else { return }
        loading = months.isEmpty
        months = await library.loadMonthGroups()
        loading = false
    }
}

struct MonthSwipeDetailView: View {
    let group: MonthGroup
    var body: some View {
        SwipeReviewView(fixedMonth: group)
    }
}
