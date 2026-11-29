//
//  VPNWatchdog.swift
//  Spoof
//
//  Vigila LocalDevVPN. Si está desactivado al abrir Spoof o se desactiva
//  mientras la usas, ejecuta al instante el Atajo "VPNOn" (nombre
//  configurable en Ajustes ▸ LocalDevVPN).
//
//  Límite de iOS: una app en segundo plano no puede abrir Atajos. Si la VPN
//  cae con Spoof en segundo plano, llega una notificación; al tocarla, Spoof
//  pasa a primer plano y ejecuta el Atajo.
//
//  Detección: interfaz utun con dirección IPv4 activa (la de LocalDevVPN;
//  los utun del sistema solo tienen IPv6). Se comprueba cada 2 s y en cada
//  cambio de red.
//

import Foundation
import Network
import UIKit
import UserNotifications

final class VPNWatchdog: ObservableObject {
    static let shared = VPNWatchdog()

    enum Keys {
        static let enabled = "vpnWatchdog.enabled"
        static let shortcutName = "vpnWatchdog.shortcutName"
    }
    static let defaultShortcutName = "VPNOn"
    /// No se relanza el Atajo más de una vez en este intervalo.
    static let retryInterval: TimeInterval = 15
    /// Si el Atajo no consigue conectarla, se deja de insistir tras estos
    /// intentos (para no saltar a Atajos una y otra vez) hasta que vuelva.
    static let maxAttemptsPerOutage = 3

    @Published private(set) var isVPNUp = true

    private var timer: Timer?
    private let monitor = NWPathMonitor()
    private var lastRun: Date = .distantPast
    private var notifiedThisOutage = false
    private var attemptsThisOutage = 0
    private var started = false

    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true
    }

    var shortcutName: String {
        let name = (UserDefaults.standard.string(forKey: Keys.shortcutName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? Self.defaultShortcutName : name
    }

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Al entrar en la app: se comprueba enseguida (tras asentarse la red).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.check(reason: "foreground") }
        }
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.check(reason: "path") }
        }
        monitor.start(queue: DispatchQueue(label: "spoof.vpn-watchdog"))

        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.check(reason: "poll") }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// wpx://vpn/<ok|error|cancel>
    func handleCallback(_ url: URL) {
        DiagnosticLog.shared.log("vpn", ["step": "callback_\(url.lastPathComponent)"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.check(reason: "callback") }
    }

    // MARK: - Interno

    private func check(reason: String) {
        let up = ConnectionDiagnostics.isTunnelInterfaceUp()
        if up != isVPNUp {
            isVPNUp = up
            DiagnosticLog.shared.log("vpn", ["step": up ? "up" : "down", "reason": reason])
            if up {
                notifiedThisOutage = false
                attemptsThisOutage = 0
                // La VPN ha vuelto: si la simulación estaba reintentando, que lo haga ya.
                SimulationHealth.shared.retryNow()
            }
        }
        guard !up, isEnabled else { return }
        // No interferir mientras el flujo del modo avión ejecuta sus Atajos.
        if case .waitingAirplaneOn = ConnectFlow.shared.phase { return }
        if case .waitingAirplaneOff = ConnectFlow.shared.phase { return }

        if UIApplication.shared.applicationState == .active {
            guard Date().timeIntervalSince(lastRun) >= Self.retryInterval,
                  attemptsThisOutage < Self.maxAttemptsPerOutage else { return }
            lastRun = Date()
            attemptsThisOutage += 1
            runShortcut()
        } else if !notifiedThisOutage {
            notifiedThisOutage = true
            notifyInBackground()
        }
    }

    private func runShortcut() {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: shortcutName),
            URLQueryItem(name: "x-success", value: "\(ConnectFlow.urlScheme)://vpn/ok"),
            URLQueryItem(name: "x-cancel", value: "\(ConnectFlow.urlScheme)://vpn/cancel"),
            URLQueryItem(name: "x-error", value: "\(ConnectFlow.urlScheme)://vpn/error")
        ]
        guard let url = components.url else { return }
        DiagnosticLog.shared.log("vpn", ["step": "run_shortcut", "name": shortcutName])
        UIApplication.shared.open(url) { opened in
            if !opened { DiagnosticLog.shared.log("vpn", ["step": "shortcut_open_failed"]) }
        }
    }

    private func notifyInBackground() {
        DiagnosticLog.shared.log("vpn", ["step": "notified_background"])
        let content = UNMutableNotificationContent()
        content.title = "LocalDevVPN se ha desactivado"
        content.body = "Toca para abrir Spoof y reactivarla con el Atajo «\(shortcutName)»."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "spoof.vpn-down", content: content, trigger: nil)
        )
    }
}
