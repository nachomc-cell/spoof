//
//  NotificationManager.swift
//  Spoof
//
//  Permiso de notificaciones y delegado común (Fase 3, paso 1).
//
//  - Pide el permiso (.alert, .sound, .badge) al primer arranque.
//  - Publica su estado para el aviso de Ajustes si está denegado.
//  - Hace de delegado de UNUserNotificationCenter: los avisos de los demás
//    servicios (renovación, VPN, salida programada, conexión perdida) se
//    muestran también con Spoof abierta.
//

import Foundation
import UIKit
import UserNotifications

extension Notification.Name {
    /// Alguien (p. ej. el widget) pide detener la simulación; la
    /// atiende MapSelectionView, que es quien la controla.
    static let stopSimulationRequested = Notification.Name("StopSimulationRequested")
}

final class NotificationManager: NSObject, ObservableObject {
    static let shared = NotificationManager()

    /// Estado del permiso, para el aviso de Ajustes.
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined

    private let center = UNUserNotificationCenter.current()

    private override init() {
        super.init()
    }

    // MARK: - Arranque

    /// Se llama una vez desde AppBootstrapper.configure(), antes de que la app
    /// termine de arrancar.
    func setUp() {
        center.delegate = self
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
        completionHandler()
    }
}
