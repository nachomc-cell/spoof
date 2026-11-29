//
//  ScheduledDeparture.swift
//  Spoof
//
//  Salida programada (Fase 2, punto 9).
//
//  Límites reales de iOS:
//    - Ninguna API pública permite que una app sin firma de pago se abra
//      sola a una hora exacta (BGTaskScheduler decide cuándo ejecuta).
//    - Mientras hay una simulación activa, Spoof sigue viva en segundo plano
//      y con la pantalla bloqueada (audio silencioso + ubicación), y un Timer
//      sí salta a su hora.
//  Por eso: al programar, Spoof empieza a simular en el ORIGEN (esperando) y
//  a la hora arranca la ruta. Si iOS cierra la app antes, no puede arrancar:
//  una notificación (30 s después de la hora) avisa para salir a mano, y al
//  abrir la app se ofrece reanudar o salir ahora.
//

import Foundation
import CoreLocation
import UserNotifications

extension Notification.Name {
    /// Ha llegado la hora de salida con la app viva: MapSelectionView arranca la ruta.
    static let scheduledDepartureFired = Notification.Name("ScheduledDepartureFired")
}

struct ScheduledEndpoint: Codable, Equatable {
    let title: String
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct ScheduledTrip: Codable, Equatable {
    let date: Date
    let start: ScheduledEndpoint
    let end: ScheduledEndpoint
    let mode: String
}

final class ScheduledDeparture: ObservableObject {
    static let shared = ScheduledDeparture()

    enum Status: Equatable {
        case none
        /// Programada en esta sesión de la app: esperando en el origen.
        case waiting
        /// Había una salida guardada pero la app se cerró: no hay temporizador.
        case interrupted
    }

    static let notificationID = "spoof.scheduled-departure"
    static let notificationDelay: TimeInterval = 30
    private static let storageKey = "scheduledDeparture.trip"

    @Published private(set) var trip: ScheduledTrip?
    @Published private(set) var status: Status = .none

    private var timer: Timer?

    private init() {
        // Una salida guardada de una ejecución anterior: la app se cerró.
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(ScheduledTrip.self, from: data) {
            trip = saved
            status = .interrupted
            DiagnosticLog.shared.log("schedule", [
                "step": "interrupted",
                "past_due": saved.date <= Date()
            ])
        }
    }

    var isPastDue: Bool { (trip?.date ?? .distantFuture) <= Date() }

    // MARK: - Programar

    func schedule(_ newTrip: ScheduledTrip) {
        timer?.invalidate()
        trip = newTrip
        status = .waiting
        persist()
        startTimer(for: newTrip.date)
        scheduleNotification(for: newTrip)
        DiagnosticLog.shared.log("schedule", [
            "step": "set",
            "in_s": Int(newTrip.date.timeIntervalSinceNow),
            "mode": newTrip.mode
        ])
    }

    /// Tras un cierre: vuelve a esperar en esta sesión (con otra hora si ya pasó).
    func resume(at date: Date? = nil) {
        guard let current = trip else { return }
        schedule(ScheduledTrip(date: date ?? current.date, start: current.start, end: current.end, mode: current.mode))
    }

    /// La ruta ha arrancado (sola o a mano): se olvida la salida.
    func departed() {
        DiagnosticLog.shared.log("schedule", ["step": "departed"])
        clear()
    }

    func cancel() {
        guard trip != nil else { return }
        DiagnosticLog.shared.log("schedule", ["step": "cancelled"])
        clear()
    }

    // MARK: - Interno

    private func startTimer(for date: Date) {
        let fire = max(date, Date().addingTimeInterval(1))
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            self?.fired()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fired() {
        guard status == .waiting else { return }
        DiagnosticLog.shared.log("schedule", ["step": "fired", "late_s": Int(-(trip?.date.timeIntervalSinceNow ?? 0))])
        NotificationCenter.default.post(name: .scheduledDepartureFired, object: nil)
    }

    private func scheduleNotification(for trip: ScheduledTrip) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        let content = UNMutableNotificationContent()
        content.title = "Salida programada"
        content.body = "Spoof no pudo arrancar la ruta sola (iOS la cerró). Toca para salir hacia \(trip.end.title)."
        content.sound = .default
        let interval = max(1, trip.date.addingTimeInterval(Self.notificationDelay).timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: trigger))
    }

    private func clear() {
        timer?.invalidate()
        timer = nil
        trip = nil
        status = .none
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }

    private func persist() {
        if let trip, let data = try? JSONEncoder().encode(trip) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
