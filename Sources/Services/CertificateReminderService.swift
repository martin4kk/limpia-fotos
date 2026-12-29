import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class CertificateReminderService: ObservableObject {
    @Published private(set) var installDate: Date
    @Published var remindersEnabled: Bool {
        didSet {
            UserDefaults.standard.set(remindersEnabled, forKey: remindersKey)
            Task { await syncNotifications() }
        }
    }

    private let installDateKey = "sideload.installTimestamp"
    private let buildStampKey = "sideload.executableTimestamp"
    private let remindersKey = "sideload.remindersEnabled"
    private let ttlSeconds: TimeInterval = 7 * 24 * 3600

    init() {
        let defaults = UserDefaults.standard
        let currentExecTimestamp = Self.executableModificationTimestamp()
        let storedExecTimestamp = defaults.double(forKey: buildStampKey)
        let storedInstall = defaults.double(forKey: installDateKey)

        if storedInstall <= 0 || abs(currentExecTimestamp - storedExecTimestamp) > 2.0 {
            let now = Date()
            installDate = now
            defaults.set(now.timeIntervalSince1970, forKey: installDateKey)
            defaults.set(currentExecTimestamp, forKey: buildStampKey)
        } else {
            installDate = Date(timeIntervalSince1970: storedInstall)
        }

        if defaults.object(forKey: remindersKey) == nil {
            remindersEnabled = false
        } else {
            remindersEnabled = defaults.bool(forKey: remindersKey)
        }
    }

    var expirationDate: Date {
        installDate.addingTimeInterval(ttlSeconds)
    }

    var remainingSeconds: TimeInterval {
        max(0, expirationDate.timeIntervalSinceNow)
    }

    var daysRemaining: Int {
        Int(ceil(remainingSeconds / 86_400.0))
    }

    var remainingFraction: Double {
        min(1.0, max(0.0, remainingSeconds / ttlSeconds))
    }

    var statusColor: Color {
        if daysRemaining >= 4 { return .green }
        if daysRemaining >= 2 { return .orange }
        return .red
    }

    var statusTitle: String {
        if remainingSeconds <= 0 {
            return "Renovación pendiente en Sideloadly"
        }
        if daysRemaining == 1 {
            return "Vence en menos de 24 h"
        }
        return "\(daysRemaining) días activos de certificado"
    }

    func markRenewedToday() {
        let now = Date()
        installDate = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: installDateKey)
        UserDefaults.standard.set(Self.executableModificationTimestamp(), forKey: buildStampKey)
        Task { await syncNotifications() }
    }

    func enableReminders() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        remindersEnabled = granted
    }

    func syncNotifications() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [
            "limpiafotos.cert.day5",
            "limpiafotos.cert.day6"
        ])

        guard remindersEnabled else { return }

        let schedules: [(id: String, offsetDays: Double, title: String, body: String)] = [
            (
                "limpiafotos.cert.day5",
                5.0,
                "Renová Limpia Fotos (faltan 2 días)",
                "Prendé tu PC en la misma red Wi-Fi o conectá el iPhone para que Sideloadly renueve el certificado de 7 días."
            ),
            (
                "limpiafotos.cert.day6",
                6.2,
                "¡Tu certificado vence mañana!",
                "Abrí Sideloadly en Windows para refrescar Limpia Fotos y que no deje de estar disponible."
            )
        ]

        for item in schedules {
            let fireDate = installDate.addingTimeInterval(item.offsetDays * 86_400)
            let delay = fireDate.timeIntervalSinceNow
            guard delay > 60 else { continue }

            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            let req = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            try? await center.add(req)
        }
    }

    private static func executableModificationTimestamp() -> TimeInterval {
        guard let execURL = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: execURL.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return 0
        }
        return modDate.timeIntervalSince1970
    }
}
