//
//  DiagnosticLog.swift
//  Spoof
//
//  Registro de diagnóstico persistente (JSON Lines, un archivo por día).
//  Carpeta: Documents/diag/AAAA-MM-DD.jsonl (visible en la app Archivos).
//
//  Eventos ("ev"):
//    boot        arranque de la app (versión, iOS, modelo, zona horaria)
//    send        cada envío de coordenada (incluye el reenvío de cada 4 s)
//    clear       borrado de la simulación (volver a la ubicación real)
//    ffi_error   error de idevice en una etapa concreta (tunnel, rsd, dvt, set, reuse)
//    dvt_open    se ha abierto una sesión DVT nueva (conexión o reconexión)
//    net         cambio de red (NWPathMonitor)
//    tunnel      cambio de estado del túnel general
//    ddi         cambio de estado de la DDI montada
//    sim         la simulación se activa o se desactiva / cambia la coordenada
//    app         primer plano / segundo plano / pantalla bloqueada o desbloqueada
//    audio       interrupciones del audio silencioso que mantiene viva la app
//    selfcheck   lo que lee ESTA app por CoreLocation mientras simula:
//                kind "tick" (cada 30 s, última conocida), "fresh" (lectura nueva
//                tras cada tic), "mismatch" (se aleja >1 km del punto simulado) o
//                "pre_sim" (lectura anterior al primer envío correcto: ubicación real
//                en caché, no es una fuga; siempre con mismatch:false)
//    loc_auth    cambio de autorización de ubicación
//
//  ATENCIÓN: el evento "selfcheck" puede contener tu ubicación REAL.
//  No compartas el registro en público.
//

import Foundation
import Network
import UIKit
import CoreLocation
import AVFoundation
import Combine
import idevice

// MARK: - Envoltorios de las funciones de simulación

/// Sustituye a la función original (renombrada a `simulate_location_raw`
/// en IdeviceFFIBridge.swift). Todos los llamadores existentes siguen
/// usando este nombre, así que cada envío queda registrado.
func simulate_location(_ deviceIP: String, _ latitude: Double, _ longitude: Double, _ pairingFile: String) -> Int32 {
    // Reconexión: mientras falla, los reintentos se espacian (2, 4, 8… 10 s).
    if SimulationHealth.shared.shouldThrottle() {
        return SimulationHealth.throttledCode
    }
    let started = Date()
    let code = simulate_location_raw(deviceIP, latitude, longitude, pairingFile)
    if code == 0 { DiagnosticLog.shared.markOkSend() }
    SimulationHealth.shared.record(code: code)
    DiagnosticLog.shared.log("send", [
        "lat": latitude,
        "lon": longitude,
        "code": Int(code),
        "result": DiagnosticLog.locationStatusName(code),
        "ms": Int(Date().timeIntervalSince(started) * 1000)
    ])
    return code
}

/// Sustituye a la función original (renombrada a `clear_simulated_location_raw`).
func clear_simulated_location() -> Int32 {
    let code = clear_simulated_location_raw()
    DiagnosticLog.shared.resetOkSend()
    SimulationHealth.shared.reset()
    DiagnosticLog.shared.log("clear", [
        "code": Int(code),
        "result": code == 0 ? "ok" : "clear_failed"
    ])
    return code
}

// MARK: - Registro

final class DiagnosticLog: NSObject {
    static let shared = DiagnosticLog()

    /// Días de registro que se conservan.
    static let retentionDays = 14

    let directoryURL: URL = URL.documentsDirectory.appendingPathComponent("diag", isDirectory: true)

    private let queue = DispatchQueue(label: "spoof.diagnostic-log", qos: .utility)
    private var handle: FileHandle?
    private var handleDay: String?
    private var started = false

    private let pathMonitor = NWPathMonitor()
    private var cancellables = Set<AnyCancellable>()

    // Comprobación propia de CoreLocation (solo mientras hay simulación activa).
    private var selfCheckManager: CLLocationManager?
    private var selfCheckTimer: Timer?
    /// La próxima lectura de CoreLocation se registra (tras cada tic del temporizador).
    private var logNextUpdate = true
    private var lastMismatchLog: Date = .distantPast

    /// Hora del primer envío correcto de la simulación actual. Las lecturas
    /// de CoreLocation con timestamp anterior son ubicación real en caché
    /// (todavía no simulada) y se marcan como "pre_sim", no como fuga.
    private var firstOkSendAt: Date?
    private let okSendLock = NSLock()

    func markOkSend() {
        okSendLock.lock()
        if firstOkSendAt == nil { firstOkSendAt = Date() }
        okSendLock.unlock()
    }

    func resetOkSend() {
        okSendLock.lock()
        firstOkSendAt = nil
        okSendLock.unlock()
    }

    /// true si la lectura es anterior al primer envío correcto (o aún no hay ninguno).
    private func isPreSimulation(_ location: CLLocation) -> Bool {
        okSendLock.lock()
        defer { okSendLock.unlock() }
        guard let firstOkSendAt else { return true }
        return location.timestamp < firstOkSendAt
    }
    static let selfCheckInterval: TimeInterval = 30
    /// Si lo que lee la app se aleja más de esto de la coordenada simulada,
    /// se registra al momento (posible filtración de la ubicación real).
    static let mismatchThresholdMeters: CLLocationDistance = 1000

    private let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private override init() {
        super.init()
    }

    // MARK: Arranque

    /// Se llama una vez desde AppBootstrapper.configure().
    func start() {
        guard !started else { return }
        started = true

        queue.async { self.purgeOldFiles() }

        log("boot", [
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
            "bundle": Bundle.main.bundleIdentifier ?? "?",
            "ios": UIDevice.current.systemVersion,
            "model": Self.machineIdentifier(),
            "tz": TimeZone.current.identifier
        ])

        startNetworkMonitor()
        observeAppState()
        observeAudio()
        DispatchQueue.main.async { self.observeSessionAndTunnel() }
    }

    // MARK: Escritura

    /// Añade una línea al registro. Seguro desde cualquier hilo.
    func log(_ event: String, _ fields: [String: Any] = [:]) {
        let now = Date()
        let appState = Self.currentAppStateName()
        queue.async {
            var record = fields
            record["t"] = self.timestampFormatter.string(from: now)
            record["ev"] = event
            if record["app"] == nil, let appState { record["app"] = appState }
            guard JSONSerialization.isValidJSONObject(record),
                  var data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else {
                return
            }
            data.append(0x0A) // salto de línea
            self.write(data, day: self.dayFormatter.string(from: now))
        }
    }

    /// Registra un error de idevice SIN liberarlo (quien llama sigue
    /// llamando a idevice_error_free después).
    func ffiError(_ stage: String, _ error: UnsafeMutablePointer<IdeviceFfiError>?) {
        guard let error else { return }
        let message = error.pointee.message.map { String(cString: $0) } ?? ""
        log("ffi_error", [
            "stage": stage,
            "code": Int(error.pointee.code),
            "sub": Int(error.pointee.sub_code),
            "msg": message
        ])
    }

    /// Archivos de registro, del más reciente al más antiguo.
    func logFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        return files
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Borra todos los archivos de registro. El registro sigue funcionando:
    /// la siguiente línea crea el archivo del día de nuevo.
    func deleteAllLogs(completion: @escaping () -> Void) {
        queue.async {
            try? self.handle?.close()
            self.handle = nil
            self.handleDay = nil
            for url in self.logFiles() {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async(execute: completion)
        }
        log("diag", ["action": "logs_deleted"])
    }

    private func write(_ data: Data, day: String) {
        if handleDay != day || handle == nil {
            try? handle?.close()
            handle = nil
            handleDay = day
            let fm = FileManager.default
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let url = directoryURL.appendingPathComponent("\(day).jsonl")
            if !fm.fileExists(atPath: url.path) {
                // Escribible con la pantalla bloqueada (tras el primer desbloqueo).
                fm.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
                )
            }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        try? handle?.write(contentsOf: data)
    }

    private func purgeOldFiles() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.retentionDays, to: Date()) ?? .distantPast
        let cutoffName = dayFormatter.string(from: cutoff)
        for url in logFiles() where url.deletingPathExtension().lastPathComponent < cutoffName {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Red

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let status: String
            switch path.status {
            case .satisfied: status = "satisfied"
            case .unsatisfied: status = "unsatisfied"
            case .requiresConnection: status = "requiresConnection"
            @unknown default: status = "unknown"
            }
            self?.log("net", [
                "status": status,
                "wifi": path.usesInterfaceType(.wifi),
                "cellular": path.usesInterfaceType(.cellular),
                "other": path.usesInterfaceType(.other),
                "expensive": path.isExpensive,
                "constrained": path.isConstrained,
                "ifaces": path.availableInterfaces.map { $0.name }
            ])
        }
        pathMonitor.start(queue: DispatchQueue(label: "spoof.diagnostic-net"))
    }

    // MARK: Estado de la app

    private func observeAppState() {
        let center = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "active"),
            (UIApplication.willResignActiveNotification, "resign_active"),
            (UIApplication.didEnterBackgroundNotification, "background"),
            (UIApplication.willEnterForegroundNotification, "foreground"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "locked"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "unlocked"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory_warning"),
            (UIApplication.willTerminateNotification, "terminate")
        ]
        for (name, label) in events {
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.log("app", ["state": label])
            }
        }
    }

    private static func currentAppStateName() -> String? {
        guard Thread.isMainThread else { return nil }
        switch UIApplication.shared.applicationState {
        case .active: return "fg"
        case .inactive: return "inactive"
        case .background: return "bg"
        @unknown default: return "unknown"
        }
    }

    // MARK: Audio

    private func observeAudio() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            self?.log("audio", ["type": type == .began ? "interruption_began" : "interruption_ended"])
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            self?.log("audio", ["type": "media_services_reset"])
        }
    }

    // MARK: Sesión de simulación, túnel y DDI

    private func observeSessionAndTunnel() {
        let session = LocationSimulationSession.shared
        session.$isActive
            .removeDuplicates()
            .sink { [weak self] active in
                self?.log("sim", ["active": active])
                if active {
                    SimulationHealth.requestNotificationPermission()
                } else {
                    NotificationManager.shared.simulationStopped()
                    self?.resetOkSend()
                    SimulationHealth.shared.reset()
                }
                if active { self?.startSelfCheck() } else { self?.stopSelfCheck() }
            }
            .store(in: &cancellables)

        session.$coordinate
            .compactMap { $0 }
            .removeDuplicates { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            .sink { [weak self] c in
                // Durante una ruta la coordenada cambia cada segundo; eso ya
                // queda en "send" y "route_tick".
                guard session.routeCoordinates == nil else { return }
                self?.log("sim", ["target_lat": c.latitude, "target_lon": c.longitude])
            }
            .store(in: &cancellables)

        let tunnel = TunnelManager.shared
        tunnel.$isConnected
            .removeDuplicates()
            .sink { [weak self] connected in
                self?.log("tunnel", ["connected": connected])
            }
            .store(in: &cancellables)

        tunnel.$lastError
            .compactMap { $0 }
            .sink { [weak self] error in
                // Con una simulación activa, el túnel de la simulación es
                // independiente: un fallo del túnel general es solo un aviso.
                let simActive = LocationSimulationSession.shared.isActive
                self?.log("tunnel", [
                    "level": simActive ? "warning" : "error",
                    "sim_active": simActive,
                    "error_code": error.code,
                    "error_domain": error.domain,
                    "msg": error.localizedDescription
                ])
            }
            .store(in: &cancellables)

        MountingProgress.shared.$coolisMounted
            .removeDuplicates()
            .sink { [weak self] mounted in
                self?.log("ddi", ["mounted": mounted])
            }
            .store(in: &cancellables)
    }

    // MARK: Comprobación propia (selfcheck)

    private func startSelfCheck() {
        guard selfCheckManager == nil else { return }
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        selfCheckManager = manager
        logNextUpdate = true
        manager.startUpdatingLocation()

        // Con una ubicación simulada fija, CoreLocation casi no entrega
        // lecturas nuevas (sobre todo en segundo plano), así que no se puede
        // depender de didUpdateLocations. Cada 30 s:
        //  1) se registra la última ubicación conocida (kind "tick"), y
        //  2) se reinician las actualizaciones para forzar una lectura nueva,
        //     que se registra al llegar (kind "fresh").
        // El temporizador va en el RunLoop principal en modo .common, igual
        // que el reenvío de 4 s, que sí funciona en segundo plano.
        let timer = Timer(timeInterval: Self.selfCheckInterval, repeats: true) { [weak self] _ in
            self?.selfCheckTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        selfCheckTimer = timer
    }

    private func stopSelfCheck() {
        selfCheckTimer?.invalidate()
        selfCheckTimer = nil
        selfCheckManager?.stopUpdatingLocation()
        selfCheckManager?.delegate = nil
        selfCheckManager = nil
    }

    private func selfCheckTick() {
        guard let manager = selfCheckManager else { return }
        if let location = manager.location {
            logSelfCheck(location, kind: "tick")
        } else {
            log("selfcheck", ["kind": "tick", "error": "no_location"])
        }
        logNextUpdate = true
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
    }

    private func logSelfCheck(_ location: CLLocation, kind: String) {
        var distance: CLLocationDistance?
        if let target = LocationSimulationSession.shared.coordinate {
            distance = location.distance(from: CLLocation(latitude: target.latitude, longitude: target.longitude))
        }
        let preSim = isPreSimulation(location)
        // Una lectura previa a la simulación no cuenta como discrepancia.
        let mismatch = !preSim && (distance ?? 0) > Self.mismatchThresholdMeters
        var fields: [String: Any] = [
            "kind": preSim ? "pre_sim" : kind,
            "lat": location.coordinate.latitude,
            "lon": location.coordinate.longitude,
            "acc": location.horizontalAccuracy,
            "age_s": Int(Date().timeIntervalSince(location.timestamp)),
            "mismatch": mismatch
        ]
        if let distance { fields["dist_to_sim_m"] = Int(distance) }
        if let source = location.sourceInformation {
            fields["simulated"] = source.isSimulatedBySoftware
            fields["accessory"] = source.isProducedByAccessory
        }
        log("selfcheck", fields)
        // La propia app lee la ubicación REAL con la simulación activa: iOS la
        // ha cortado sin que fallen los envíos. Se fuerza una sesión nueva.
        if mismatch, location.sourceInformation?.isSimulatedBySoftware == false {
            SimulationHealth.shared.reportRealLocationSeen()
        }
    }

    private func isMismatch(_ location: CLLocation) -> Bool {
        guard let target = LocationSimulationSession.shared.coordinate else { return false }
        let distance = location.distance(from: CLLocation(latitude: target.latitude, longitude: target.longitude))
        return distance > Self.mismatchThresholdMeters
    }

    // MARK: Utilidades

    static func locationStatusName(_ code: Int32) -> String {
        // Mismos valores que LocationSimulationStatus en IdeviceFFIBridge.swift
        switch code {
        case 0: return "ok"
        case 1: return "invalid_ip"
        case 2: return "pairing_read"
        case 3: return "tunnel_create"
        case 9: return "remote_server"
        case 10: return "dvt_location_service"
        case 11: return "location_set"
        case 12: return "location_clear"
        case 13: return "throttled"
        default: return "code_\(code)"
        }
    }

    private static func machineIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension DiagnosticLog: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === selfCheckManager, let location = locations.last else { return }
        let now = Date()
        if logNextUpdate {
            // Primera lectura tras el arranque o tras cada tic de 30 s.
            logNextUpdate = false
            logSelfCheck(location, kind: "fresh")
        } else if !isPreSimulation(location), isMismatch(location), now.timeIntervalSince(lastMismatchLog) >= 5 {
            // Posible filtración: se registra al momento (como mucho cada 5 s).
            lastMismatchLog = now
            logSelfCheck(location, kind: "mismatch")
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        log("selfcheck", ["error": error.localizedDescription])
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status: String
        switch manager.authorizationStatus {
        case .notDetermined: status = "notDetermined"
        case .restricted: status = "restricted"
        case .denied: status = "denied"
        case .authorizedAlways: status = "always"
        case .authorizedWhenInUse: status = "whenInUse"
        @unknown default: status = "unknown"
        }
        log("loc_auth", ["status": status])
    }
}
