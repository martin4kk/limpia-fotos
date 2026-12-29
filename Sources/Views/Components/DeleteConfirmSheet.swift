import SwiftUI
import UIKit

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
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.12))
                    .frame(width: 72, height: 72)
                Image(systemName: "trash.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.red)
            }

            VStack(spacing: 6) {
                Text("Eliminar \(count) \(count == 1 ? "elemento" : "elementos")")
                    .font(.title3.bold())

                Text("Vas a liberar \(Format.bytes(bytes))")
                    .font(.headline)
                    .foregroundStyle(.green)

                Text("Se moverán a “Eliminados recientemente” en Fotos por seguridad.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            Toggle("No volver a pedir confirmación", isOn: $remember)
                .font(.subheadline)
                .padding(.horizontal, 8)

            HStack(spacing: 12) {
                Button("Cancelar", role: .cancel) { onCancel() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                Button("Eliminar", role: .destructive) {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onConfirm(remember)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(24)
        .presentationDetents([.height(370)])
    }
}

extension View {
    func resultAlert(_ text: Binding<String?>) -> some View {
        alert(
            "Operación completada",
            isPresented: Binding(
                get: { text.wrappedValue != nil },
                set: { if !$0 { text.wrappedValue = nil } }
            )
        ) {
            Button("Abrir Fotos") {
                text.wrappedValue = nil
                if let url = URL(string: "photos-redirect://") {
                    UIApplication.shared.open(url)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(text.wrappedValue ?? "")
        }
    }
}
