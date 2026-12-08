import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var library: PhotoLibraryService
    let go: (AppTab) -> Void

    @State private var free: Int64? = Format.freeSpace()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if library.hasAccess {
                        stats
                        freeSpaceCard
                        actions
                    } else {
                        accessCard
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Limpia Fotos")
            .onAppear {
                library.refreshCounts()
                free = Format.freeSpace()
            }
        }
    }

    private var stats: some View {
        HStack(spacing: 12) {
            StatTile(icon: "photo", value: library.photoCount, label: "Fotos", color: .blue)
            StatTile(icon: "video", value: library.videoCount, label: "Videos", color: .purple)
            StatTile(icon: "camera.viewfinder", value: library.screenshotCount, label: "Capturas", color: .orange)
        }
    }

    private var freeSpaceCard: some View {
        HStack {
            Image(systemName: "internaldrive")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Libre en el iPhone").font(.subheadline).foregroundStyle(.secondary)
                Text(free.map(Format.bytes) ?? "—").font(.title3.bold())
            }
            Spacer()
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private var actions: some View {
        VStack(spacing: 12) {
            ActionButton(title: "Limpiar capturas", icon: "camera.viewfinder", color: .orange) {
                go(.screenshots)
            }
            ActionButton(title: "Modo swipe", icon: "hand.draw", color: .indigo) {
                go(.swipe)
            }
        }
    }

    private var accessCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
            Text("Necesito acceso a tus fotos")
                .font(.title3.bold())

            if library.status == .notDetermined {
                Button("Permitir acceso") {
                    Task { await library.requestAccess() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button("Abrir Ajustes") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct StatTile: View {
    let icon: String
    let value: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3).foregroundStyle(color)
            Text("\(value)").font(.title2.bold()).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct ActionButton: View {
    let title: String
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(color)
                Text(title).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}
