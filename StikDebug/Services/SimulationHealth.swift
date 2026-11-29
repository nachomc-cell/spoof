//
//  SimulationHealth.swift
//  Spoof
//
//  Reconexión automática (Fase 2, punto 3).
//
//  Todos los envíos pasan por simulate_location() (DiagnosticLog.swift), que
//  informa aquí del resultado. Si un envío falla, simulate_location_raw ya
//  descarta la sesión DVT rota y el siguiente envío abre una nueva; este
//  monitor:
//    - espacia los reintentos (2, 4, 8… hasta 10 s) para no saturar,
//    - publica el estado para el aviso en pantalla,
//    - fuerza una sesión nueva si la propia app lee la ubicación real
//      (iOS ha cortado la simulación sin que el envío falle),
//    - con solo datos móviles, ofrece (o lanza con Atajos) el modo avión,
//    - avisa con una notificación si la app está en segundo plano.
//
//  No hay límite de tiempo: se reintenta hasta que el usuario detiene.
//

import Foundation
import UIKit
import UserNotifications

/// Descarta la sesión de simulación actual; el siguiente envío abrirá otra.
func reset_location_session() {
    LocationSimulationCommandQueue.shared.async {
        reset_location_session_raw()
    }
}

final class SimulationHealth: ObservableObject {
    static let shared = SimulationHealth()

    /// Código devuelto cuando se omite un envío por la espera entre reintentos.
    static let throttledCode: Int32 = 13
    /// Tras este tiempo fallando se considera conexión perdida (aviso fuerte).
    static let lostAfter: TimeInterval = 15
    static let maxBackoff: TimeInterval = 10

    enum State: Equatable {
        case healthy
        case reconnecting(since: Date, attempts: Int)
        case lost(since: Date, attempts: Int)
        case recovered(at: Date)
    }

    @Published private(set) var state: State = .healthy

    private let lock = NSLock()
    private var failingSince: Date?
    private var attempts = 0
    private var nextAttempt: Date = .distantPast
    private var lastForcedReset: Date = .distantPast
    private var notifiedLoss = false
    private var recoveredDismiss: DispatchWorkItem?

    private init() {
        // Al volver a la app con la conexión perdida, solo datos y Atajos:
        // modo avión automático.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, case .lost = self.state,
                  ConnectFlow.shared.useShortcuts, ConnectFlow.shared.isCellularOnly else { return }
            ConnectFlow.shared.beginRepair()
        }
    }

    var isFailing: Bool {
        switch state {
        case .reconnecting, .lost: return true
        default: return false
        }
    }

    // MARK: - Llamado desde simulate_location (cola de comandos)

    /// true si ahora toca omitir el envío por la espera entre reintentos.
    func shouldThrottle() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return failingSince != nil && Date() < nextAttempt
    }

    func record(code: Int32) {
        guard code != Self.throttledCode else { return }
        // Solo con una simulación en marcha: un primer intento fallido (p. ej.
        // sin VPN) ya lo muestra la propia pantalla con su alerta.
        let simulationActive = LocationSimulationSession.shared.isActive
        lock.lock()
        if !simulationActive && failingSince == nil {
            lock.unlock()
            return
        }
        let now = Date()
        var event: [String: Any]?
        if code == 0 {
            if let since = failingSince {
                event = ["step": "recovered", "after_s": Int(now.timeIntervalSince(since)), "attempts": attempts]
                failingSince = nil
                attempts = 0
                nextAttempt = .distantPast
                notifiedLoss = false
                lock.unlock()
                publish(.recovered(at: now))
                ConnectFlow.shared.repairSucceeded()
                log(event)
                return
            }
            lock.unlock()
            return
        }
        // Fallo: espera exponencial hasta el siguiente intento.
        if failingSince == nil {
            failingSince = now
            event = ["step": "failing", "code": Int(code)]
        }
        attempts += 1
        let backoff = min(Self.maxBackoff, pow(2, Double(min(attempts, 4))))
        nextAttempt = now.addingTimeInterval(backoff)
        let since = failingSince ?? now
        let lost = now.timeIntervalSince(since) >= Self.lostAfter
        let shouldNotify = lost && !notifiedLoss
        if shouldNotify { notifiedLoss = true }
        let count = attempts
        lock.unlock()

        publish(lost ? .lost(since: since, attempts: count) : .reconnecting(since: since, attempts: count))
        log(event)
        if lost && shouldNotify {
            log(["step": "lost", "attempts": count])
            DispatchQueue.main.async { self.connectionLost() }
        }
    }

    // MARK: - Acciones

    /// La propia app ha leído la ubicación real: la sesión ya no simula.
    func reportRealLocationSeen() {
        lock.lock()
        let now = Date()
        guard now.timeIntervalSince(lastForcedReset) > 30 else { lock.unlock(); return }
        lastForcedReset = now
        lock.unlock()
        log(["step": "forced_reset", "reason": "real_location_seen"])
        reset_location_session()
    }

    /// "Reintentar ahora": anula la espera.
    func retryNow() {
        lock.lock(); nextAttempt = .distantPast; lock.unlock()
        log(["step": "retry_now"])
    }

    /// Se ha parado la simulación: se olvida el estado.
    func reset() {
        lock.lock()
        failingSince = nil; attempts = 0; nextAttempt = .distantPast; notifiedLoss = false
        lock.unlock()
        publish(.healthy)
    }

    /// Permiso de notificaciones (se pide al empezar a simular).
    static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: - Interno

    private func connectionLost() {
        if UIApplication.shared.applicationState == .active {
            // En primer plano con solo datos y Atajos configurados: modo avión automático.
            if ConnectFlow.shared.useShortcuts && ConnectFlow.shared.isCellularOnly {
                ConnectFlow.shared.beginRepair()
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Spoof ha perdido la conexión"
        content.body = ConnectFlow.shared.isCellularOnly
            ? "Abre Spoof: hace falta el modo avión unos segundos para reconectar."
            : "Abre Spoof para reconectar la simulación."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "spoof.connection-lost", content: content, trigger: nil)
        )
    }

    private func publish(_ newState: State) {
        DispatchQueue.main.async {
            self.recoveredDismiss?.cancel()
            self.state = newState
            if case .recovered = newState {
                let work = DispatchWorkItem { [weak self] in
                    if case .recovered = self?.state { self?.state = .healthy }
                }
                self.recoveredDismiss = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
            }
        }
    }

    private func log(_ fields: [String: Any]?) {
        guard let fields else { return }
        DiagnosticLog.shared.log("reconnect", fields)
    }
}
