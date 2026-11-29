//
//  NotificationManager.swift
//  Spoof
//
//  Notificaciones locales centralizadas (Fase 3, paso 1).
//
//  - Pide el permiso (.alert, .sound, .badge) al primer arranque.
//  - Registra las categorías con sus acciones y hace de delegado de
//    UNUserNotificationCenter (muestra los avisos también con la app abierta
//    y atiende la acción "Detener simulación").
//  - Avisos de la simulación: activa, tiempo activo cada 2 h, pérdida de la
//    conexión DVT y ruta completada.
//
//  Otros avisos (renovación, VPN, salida programada) siguen en sus servicios,
//  pero pasan por este mismo delegado.
//

import Foundation
import CoreLocation
import UIKit
import UserNotifications

extension Notification.Name {
    /// Alguien (notificación, widget…) pide detener la simulación; la
    /// atiende MapSelectionView, que es quien la controla.
    static let stopSimulationRequested = Notification.Name("StopSimulationRequested")
}

final class NotificationManager: NSObject, ObservableObject {
    static let shared = NotificationManager()

    enum Category {
        static let simulation = "spoof.category.simulation"
    }

    enum Action {
        static let stopSimulation = "spoof.action.stop-simulation"
    }

    enum ID {
        static let active = "spoof.simulation-active"
        static let elapsedPrefix = "spoof.simulation-elapsed-"
        static let connectionLost = "spoof.connection-lost"
        static let routeCompleted = "spoof.route-completed"
    }

    /// Cada cuánto se avisa del tiempo activo.
    static let elapsedInterval: TimeInterval = 2 * 3600
    /// Avisos de tiempo activo programados por adelantado (2 h … 24 h). Al
    /// detener se cancelan todos.
    static let elapsedReminderCount = 12

    /// Estado del permiso, para el aviso de Ajustes.
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined

    private let center = UNUserNotificationCenter.current()
    private let geocoder = CLGeocoder()
    private var simulationStart: Date?
    private var simulationName: String?

    private override init() {
        super.init()
    }

    // MARK: - Arranque

    /// Se llama una vez desde AppBootstrapper.configure(), antes de que la app
    /// termine de arrancar (requisito para recibir la acción al abrirla).
    func setUp() {
        center.delegate = self
        let stop = UNNotificationAction(
            identifier: Action.stopSimulation,
            title: "Detener simulación",
            options: [.destructive]
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Category.simulation, actions: [stop], intentIdentifiers: [], options: [])
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            DiagnosticLog.shared.log("notify", ["step": "permission", "granted": granted])
            if granted { SigningReminder.reschedule() }
            self?.refreshAuthorization()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAuthorization()
        }
    }

    func refreshAuthorization() {
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async { self?.authorization = settings.authorizationStatus }
        }
    }

    // MARK: - Simulación

    /// Simulación de un punto fijo enviada. Solo avisa al pasar de inactiva a
    /// activa; si cambia el punto con la simulación en marcha, solo se
    /// actualiza el nombre de los avisos de tiempo.
    func pointSimulationStarted(_ coordinate: CLLocationCoordinate2D, alreadyActive: Bool) {
        let fallback = String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
        if alreadyActive {
            simulationName = fallback
            scheduleElapsedReminders()
        } else {
            begin(name: fallback)
        }
        geocoder.cancelGeocode()
        geocoder.reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) { [weak self] placemarks, _ in
            guard let self, let placemark = placemarks?.first else { return }
            let parts = [placemark.name, placemark.locality].compactMap { $0 }
            var seen = Set<String>()
            let name = parts.filter { seen.insert($0).inserted }.joined(separator: ", ")
            guard !name.isEmpty else { return }
            DispatchQueue.main.async {
                guard self.simulationStart != nil else { return }
                self.simulationName = name
                self.scheduleElapsedReminders()
            }
        }
    }

    /// Una ruta ha arrancado: cuenta como simulación nueva.
    func routeSimulationStarted(origin: String, destination: String) {
        geocoder.cancelGeocode()
        begin(name: "\(origin) → \(destination)")
    }

    /// Se ha detenido la simulación: se cancelan los avisos pendientes.
    func simulationStopped() {
        guard simulationStart != nil else { return }
        simulationStart = nil
        simulationName = nil
        geocoder.cancelGeocode()
        center.removePendingNotificationRequests(withIdentifiers: elapsedIdentifiers)
        center.removeDeliveredNotifications(withIdentifiers: [ID.active] + elapsedIdentifiers)
        DiagnosticLog.shared.log("notify", ["step": "stopped"])
    }

    /// La conexión DVT lleva un rato caída (SimulationHealth: estado "lost").
    /// Mientras no hay conexión iOS vuelve a la ubicación real; Spoof sigue
    /// reintentando.
    func connectionLost(cellularOnly: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "⚠️ Conexión perdida"
        content.body = "Se ha perdido la conexión con el dispositivo. La simulación se ha detenido. "
            + (cellularOnly
               ? "Abre Spoof: hace falta el modo avión unos segundos para reconectar."
               : "Spoof sigue intentando reconectar.")
        content.sound = .default
        content.categoryIdentifier = Category.simulation
        post(ID.connectionLost, content)
    }

    /// La ruta ha llegado al destino.
    func routeCompleted(origin: String, destination: String, duration: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "✅ Ruta completada"
        content.body = "\(origin) → \(destination). Duración total: \(Self.minutes(duration))."
        content.sound = .default
        post(ID.routeCompleted, content)
    }

    // MARK: - Interno

    private func begin(name: String) {
        simulationStart = Date()
        simulationName = name
        let content = UNMutableNotificationContent()
        content.title = "📍 Simulación activa"
        content.body = "No cierres la app o se detendrá la simulación."
        content.sound = .default
        content.categoryIdentifier = Category.simulation
        post(ID.active, content)
        scheduleElapsedReminders()
        DiagnosticLog.shared.log("notify", ["step": "active"])
    }

    /// Programa los avisos de 2 h, 4 h… desde el inicio de la simulación.
    /// Con la app suspendida un Timer no saltaría, por eso se programan ya
    /// con UNTimeIntervalNotificationTrigger.
    private func scheduleElapsedReminders() {
        guard let start = simulationStart else { return }
        center.removePendingNotificationRequests(withIdentifiers: elapsedIdentifiers)
        let name = simulationName ?? "la ubicación elegida"
        for index in 1...Self.elapsedReminderCount {
            let hours = index * Int(Self.elapsedInterval / 3600)
            let interval = start.addingTimeInterval(Double(index) * Self.elapsedInterval).timeIntervalSinceNow
            guard interval > 1 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "⏱ Simulación en curso"
            content.body = "Spoof lleva \(hours)h activo simulando en \(name)."
            content.categoryIdentifier = Category.simulation
            center.add(UNNotificationRequest(
                identifier: ID.elapsedPrefix + String(index),
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            ))
        }
    }

    private var elapsedIdentifiers: [String] {
        (1...Self.elapsedReminderCount).map { ID.elapsedPrefix + String($0) }
    }

    private func post(_ identifier: String, _ content: UNMutableNotificationContent) {
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    static func minutes(_ duration: TimeInterval) -> String {
        let total = max(1, Int((duration / 60).rounded()))
        if total < 60 { return "\(total) min" }
        return "\(total / 60) h \(total % 60) min"
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// Con Spoof en primer plano los avisos también se muestran.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == Action.stopSimulation {
            DiagnosticLog.shared.log("notify", ["step": "action_stop"])
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .stopSimulationRequested, object: nil)
                completionHandler()
            }
            return
        }
        completionHandler()
    }
}
