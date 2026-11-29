//
//  ConnectFlow.swift
//  Spoof
//
//  Flujo "elegir y luego conectar" con el truco del modo avión.
//
//  Con solo datos móviles, el túnel hacia LocalDevVPN no se puede abrir; en
//  modo avión sí, y la sesión abierta sobrevive al volver a datos (probado en
//  dispositivo, ver docs/). El flujo:
//
//    1. El usuario elige el punto CON datos (mapa y buscador funcionan).
//    2. Si la red actual es solo datos móviles, se guarda la coordenada y se
//       pide el modo avión: con un Atajo (automático) o a mano.
//    3. En cuanto NWPathMonitor ve que ya no hay datos móviles, se conecta y
//       se envía la coordenada guardada (MapSelectionView recibe
//       .connectFlowReady).
//    4. Se desactiva el modo avión (Atajo o a mano) y la simulación sigue.
//
//  Si la conexión falla con el modo avión activado por el Atajo, se ejecuta
//  el Atajo de desactivar para no dejar el iPhone sin datos.
//

import Foundation
import Network
import UIKit
import CoreLocation

extension Notification.Name {
    /// Sin object: la coordenada se lee de ConnectFlow.shared.pendingCoordinate.
    static let connectFlowReady = Notification.Name("ConnectFlowReady")
}

final class ConnectFlow: ObservableObject {
    static let shared = ConnectFlow()

    /// Esquema de URL propio de la app. Neutro a propósito.
    static let urlScheme = "wpx"

    enum Phase: Equatable {
        case idle
        case waitingAirplaneOn
        case connecting
        case waitingAirplaneOff
        case finished(String)
        case failed(String)
    }

    enum Keys {
        static let useShortcuts = "connectFlow.useShortcuts"
        static let onShortcutName = "connectFlow.onShortcutName"
        static let offShortcutName = "connectFlow.offShortcutName"
    }

    static let defaultOnShortcutName = "ModoAvionOn"
    static let defaultOffShortcutName = "ModoAvionOff"

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var pendingCoordinate: CLLocationCoordinate2D?
    /// Lo pendiente es iniciar la ruta preparada (botón IR), no un punto.
    @Published private(set) var pendingIsRoute = false
    /// La red actual es solo datos móviles (sin WiFi).
    @Published private(set) var isCellularOnly = false
    /// Red actual en texto (para Ajustes ▸ Estado).
    @Published private(set) var networkLabel = "Desconocida"
    /// NWPathMonitor ya ha informado al menos una vez.
    @Published private(set) var networkKnown = false

    private let monitor = NWPathMonitor()
    private var hasWiFi = false
    private var hasCellular = false
    private var hasPath = false
    private var timeoutWork: DispatchWorkItem?
    private var dismissWork: DispatchWorkItem?
    private var connectWork: DispatchWorkItem?
    /// true si el modo avión lo ha activado el Atajo (para poder revertirlo).
    private var airplaneSetByShortcut = false
    /// Reparación de una simulación en marcha: no hay punto pendiente; los
    /// envíos ya reintentan solos y SimulationHealth avisa del éxito.
    @Published private(set) var isRepair = false

    var isActive: Bool { phase != .idle }

    var useShortcuts: Bool {
        UserDefaults.standard.bool(forKey: Keys.useShortcuts)
    }

    var onShortcutName: String {
        Self.cleanName(UserDefaults.standard.string(forKey: Keys.onShortcutName), fallback: Self.defaultOnShortcutName)
    }

    var offShortcutName: String {
        Self.cleanName(UserDefaults.standard.string(forKey: Keys.offShortcutName), fallback: Self.defaultOffShortcutName)
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi)
            let cellular = path.usesInterfaceType(.cellular)
            DispatchQueue.main.async { self?.pathChanged(wifi: wifi, cellular: cellular) }
        }
        monitor.start(queue: DispatchQueue(label: "spoof.connect-flow-net"))
    }

    // MARK: - Decisión

    /// true si hay que hacer el truco: la red actual es solo datos móviles.
    func shouldUseAirplaneFlow() -> Bool {
        hasPath && hasCellular && !hasWiFi
    }

    // MARK: - Flujo

    func begin(coordinate: CLLocationCoordinate2D, forRoute: Bool = false) {
        cancelTimers()
        pendingCoordinate = coordinate
        pendingIsRoute = forRoute
        airplaneSetByShortcut = false
        setPhase(.waitingAirplaneOn)
        DiagnosticLog.shared.log("flow", [
            "step": "begin",
            "mode": useShortcuts ? "shortcut" : "manual",
            "route": forRoute,
            "lat": coordinate.latitude,
            "lon": coordinate.longitude
        ])

        if useShortcuts {
            airplaneSetByShortcut = true
            runShortcut(onShortcutName, callbackPath: "airplane-on")
        }
        scheduleTimeout(seconds: useShortcuts ? 30 : 90) { [weak self] in
            self?.fail("No se detectó el modo avión. Vuelve a intentarlo.")
        }
        // Por si ya estaba sin datos móviles.
        pathChanged(wifi: hasWiFi, cellular: hasCellular)
    }

    /// La simulación en marcha ha perdido la conexión con solo datos móviles:
    /// modo avión (Atajo o a mano) para que los reintentos vuelvan a conectar.
    func beginRepair() {
        guard phase == .idle else { return }
        cancelTimers()
        pendingCoordinate = nil
        pendingIsRoute = false
        isRepair = true
        airplaneSetByShortcut = false
        setPhase(.waitingAirplaneOn)
        DiagnosticLog.shared.log("flow", ["step": "repair_begin", "mode": useShortcuts ? "shortcut" : "manual"])
        if useShortcuts {
            airplaneSetByShortcut = true
            runShortcut(onShortcutName, callbackPath: "airplane-on")
        }
        scheduleTimeout(seconds: useShortcuts ? 30 : 90) { [weak self] in
            self?.fail("No se detectó el modo avión. Vuelve a intentarlo.")
        }
        pathChanged(wifi: hasWiFi, cellular: hasCellular)
    }

    /// SimulationHealth: un envío ha vuelto a funcionar.
    func repairSucceeded() {
        DispatchQueue.main.async {
            guard self.isRepair else { return }
            switch self.phase {
            case .connecting:
                self.connectSucceeded()
            case .waitingAirplaneOn:
                // Se recuperó sin modo avión.
                self.finish("Conexión recuperada.")
            default:
                break
            }
        }
    }

    /// MapSelectionView avisa del resultado de la conexión.
    func connectSucceeded() {
        guard phase == .connecting else { return }
        cancelTimers()
        DiagnosticLog.shared.log("flow", ["step": "connected"])
        setPhase(.waitingAirplaneOff)
        if useShortcuts && airplaneSetByShortcut {
            runShortcut(offShortcutName, callbackPath: "airplane-off")
        }
        // Si ya hay datos o WiFi (p. ej. se conectó por WiFi), se termina.
        pathChanged(wifi: hasWiFi, cellular: hasCellular)
    }

    func connectFailed(code: Int32) {
        guard phase == .connecting else { return }
        DiagnosticLog.shared.log("flow", ["step": "connect_failed", "code": Int(code)])
        if useShortcuts && airplaneSetByShortcut {
            runShortcut(offShortcutName, callbackPath: "airplane-off")
            fail("No se pudo conectar (error \(code)). Se han vuelto a activar los datos.")
        } else {
            fail("No se pudo conectar (error \(code)). Desactiva el modo avión.")
        }
    }

    func cancel() {
        DiagnosticLog.shared.log("flow", ["step": "cancel", "phase": String(describing: phase)])
        let mustRestore = useShortcuts && airplaneSetByShortcut && !hasCellular && !hasWiFi
        cancelTimers()
        pendingCoordinate = nil
        pendingIsRoute = false
        isRepair = false
        setPhase(.idle)
        if mustRestore {
            runShortcut(offShortcutName, callbackPath: "airplane-off")
        }
    }

    func dismiss() {
        isRepair = false
        cancelTimers()
        pendingCoordinate = nil
        pendingIsRoute = false
        setPhase(.idle)
    }

    /// wpx://flow/<airplane-on|airplane-off|error|cancel>
    func handleCallback(_ url: URL) {
        let step = url.lastPathComponent
        DiagnosticLog.shared.log("flow", ["step": "callback_\(step)"])
        switch step {
        case "error", "cancel":
            if phase == .waitingAirplaneOn {
                fail("El Atajo «\(onShortcutName)» no se pudo ejecutar. Revisa su nombre en Ajustes ▸ Modo avión automático.")
            } else if phase == .waitingAirplaneOff {
                finish("Conectado. Desactiva el modo avión a mano: el Atajo «\(offShortcutName)» falló.")
            }
        default:
            // El cambio real lo detecta NWPathMonitor; aquí solo se re-evalúa.
            pathChanged(wifi: hasWiFi, cellular: hasCellular)
        }
    }

    // MARK: - Red

    private func pathChanged(wifi: Bool, cellular: Bool) {
        hasPath = true
        hasWiFi = wifi
        hasCellular = cellular
        if !networkKnown { networkKnown = true }
        let cellularOnly = cellular && !wifi
        let label = wifi ? "WiFi" : (cellular ? "Datos móviles" : "Sin red (modo avión)")
        if networkLabel != label { networkLabel = label }
        if isCellularOnly != cellularOnly { isCellularOnly = cellularOnly }

        switch phase {
        case .waitingAirplaneOn where !cellular:
            // Sin datos móviles (modo avión, con o sin WiFi): se espera un poco
            // a que la red se asiente y se conecta.
            connectWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .waitingAirplaneOn, !self.hasCellular else { return }
                self.setPhase(.connecting)
                DiagnosticLog.shared.log("flow", ["step": "connecting", "wifi": self.hasWiFi, "repair": self.isRepair])
                self.scheduleTimeout(seconds: 45) { [weak self] in
                    self?.connectFailed(code: -1)
                }
                if self.isRepair {
                    // Los envíos de la simulación en marcha reintentan solos.
                    SimulationHealth.shared.retryNow()
                } else {
                    NotificationCenter.default.post(name: .connectFlowReady, object: nil)
                }
            }
            connectWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)

        case .waitingAirplaneOff where wifi || cellular:
            DiagnosticLog.shared.log("flow", ["step": "network_back", "wifi": wifi, "cellular": cellular])
            finish(cellular && !wifi
                   ? "Listo: la simulación sigue con datos móviles."
                   : "Listo: la simulación sigue activa.")

        default:
            break
        }
    }

    // MARK: - Atajos

    private func runShortcut(_ name: String, callbackPath: String) {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "x-success", value: "\(Self.urlScheme)://flow/\(callbackPath)"),
            URLQueryItem(name: "x-cancel", value: "\(Self.urlScheme)://flow/cancel"),
            URLQueryItem(name: "x-error", value: "\(Self.urlScheme)://flow/error")
        ]
        guard let url = components.url else { return }
        DiagnosticLog.shared.log("flow", ["step": "run_shortcut", "name": name])
        DispatchQueue.main.async {
            UIApplication.shared.open(url) { opened in
                if !opened {
                    DiagnosticLog.shared.log("flow", ["step": "shortcut_open_failed", "name": name])
                }
            }
        }
    }

    // MARK: - Utilidades

    private func finish(_ message: String) {
        isRepair = false
        cancelTimers()
        pendingCoordinate = nil
        pendingIsRoute = false
        setPhase(.finished(message))
        scheduleDismiss()
    }

    private func fail(_ message: String) {
        isRepair = false
        cancelTimers()
        pendingCoordinate = nil
        pendingIsRoute = false
        DiagnosticLog.shared.log("flow", ["step": "failed", "msg": message])
        setPhase(.failed(message))
        scheduleDismiss(after: 10)
    }

    private func setPhase(_ newPhase: Phase) {
        if Thread.isMainThread {
            phase = newPhase
        } else {
            DispatchQueue.main.async { self.phase = newPhase }
        }
    }

    private func scheduleTimeout(seconds: TimeInterval, _ action: @escaping () -> Void) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem(block: action)
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func scheduleDismiss(after seconds: TimeInterval = 6) {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .finished, .failed: self.setPhase(.idle)
            default: break
            }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelTimers() {
        timeoutWork?.cancel(); timeoutWork = nil
        dismissWork?.cancel(); dismissWork = nil
        connectWork?.cancel(); connectWork = nil
    }

    private static func cleanName(_ value: String?, fallback: String) -> String {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
