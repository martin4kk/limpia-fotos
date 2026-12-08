import SwiftUI

struct DeleteRequest: Identifiable {
    let id = UUID()
    let items: [MediaItem]

    var bytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
}

struct DeleteConfirmSheet: View {
    let count: Int
    let bytes: Int64
    let onConfirm: (Bool) -> Void
    let onCancel: () -> Void

    @State private var remember = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 54))
                .foregroundStyle(.red)

            Text("Eliminar \(count) \(count == 1 ? "elemento" : "elementos")")
                .font(.title3.bold())

            Text("Liberás \(Format.bytes(bytes))")
                .font(.headline)
                .foregroundStyle(.secondary)

            Toggle("Recordar mi elección", isOn: $remember)
                .padding(.horizontal, 8)

            HStack(spacing: 12) {
                Button("Cancelar", role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                Button("Eliminar", role: .destructive) { onConfirm(remember) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(24)
        .presentationDetents([.height(340)])
    }
}

extension View {
    func resultAlert(_ text: Binding<String?>) -> some View {
        alert(
            "Listo",
            isPresented: Binding(
                get: { text.wrappedValue != nil },
                set: { if !$0 { text.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(text.wrappedValue ?? "")
        }
    }
}
