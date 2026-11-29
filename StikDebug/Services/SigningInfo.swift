//
//  SigningInfo.swift
//  Spoof
//
//  Caducidad de la firma: se lee del perfil de aprovisionamiento que
//  SideStore incrusta en la app (embedded.mobileprovision, un plist dentro
//  de una firma CMS). Con Apple ID gratuito caduca a los 7 días.
//

import Foundation

struct SigningInfo {
    let expirationDate: Date
    let creationDate: Date?
    let teamName: String?

    var daysLeft: Double { expirationDate.timeIntervalSinceNow / 86_400 }

    static func current() -> SigningInfo? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // El plist va en claro dentro del contenedor CMS.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let expiration = plist["ExpirationDate"] as? Date else { return nil }
        return SigningInfo(
            expirationDate: expiration,
            creationDate: plist["CreationDate"] as? Date,
            teamName: plist["TeamName"] as? String
        )
    }
}

// MARK: - Recordatorio de renovación

import UIKit
import UserNotifications

/// Avisa si Spoof lleva 3 días o más sin renovarse en SideStore.
///
/// La fecha de la última renovación es la de creación del perfil que
/// SideStore incrusta al firmar. Se programan avisos a los 3, 4, 5 y 6 días;
/// cada vez que Spoof se abre se recalculan. Si renuevas sin abrir Spoof,
/// alguno puede llegar de más: el texto lo indica.
enum SigningReminder {
    static let firstReminderDay = 3
    private static let identifiers = (3...6).map { "spoof.signing-reminder-\($0)" }

    /// Al arrancar: pide permiso de notificaciones (iOS solo pregunta la primera
    /// vez), reprograma y vuelve a hacerlo cada vez que la app pasa a primer plano.
    static func setUp() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DiagnosticLog.shared.log("signing", ["step": "notification_permission", "granted": granted])
            if granted { reschedule() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            reschedule()
        }
    }

    static func lastRefresh(_ info: SigningInfo) -> Date {
        info.creationDate ?? info.expirationDate.addingTimeInterval(-7 * 86_400)
    }

    static func daysSinceRefresh(_ info: SigningInfo) -> Double {
        Date().timeIntervalSince(lastRefresh(info)) / 86_400
    }

    static func reschedule() {
        guard let info = SigningInfo.current() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        let refreshed = lastRefresh(info)
        let expiry = info.expirationDate.formatted(date: .abbreviated, time: .shortened)
        var scheduled = 0
        for (index, day) in (3...6).enumerated() {
            let fireDate = refreshed.addingTimeInterval(Double(day) * 86_400)
            let interval = fireDate.timeIntervalSinceNow
            guard interval > 60, fireDate < info.expirationDate else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Renueva tus apps en SideStore"
            content.body = "Hace \(day) días que Spoof no se renueva y caduca el \(expiry). Abre SideStore con WiFi y toca Renovar. Si ya lo hiciste, ignora este aviso."
            content.sound = .default
            center.add(UNNotificationRequest(
                identifier: identifiers[index],
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            ))
            scheduled += 1
        }
        DiagnosticLog.shared.log("signing", [
            "step": "reminders",
            "days_since_refresh": (daysSinceRefresh(info) * 10).rounded() / 10,
            "days_left": (info.daysLeft * 10).rounded() / 10,
            "scheduled": scheduled
        ])
    }
}
