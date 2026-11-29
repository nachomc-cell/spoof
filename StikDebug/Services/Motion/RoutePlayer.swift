//
//  RoutePlayer.swift
//  Spoof
//
//  Reproductor de rutas a 1 Hz basado en el reloj (docs/FASE2_movimiento.md §5).
//
//  En cada tick la posición se calcula para la hora real:
//      t_plan = tiempo acumulado + (ahora − inicio del tramo actual) × multiplicador
//  así un tick tardío o un envío lento no acumulan retraso: el siguiente se
//  pone al día solo. El Timer va en el RunLoop principal en modo .common,
//  igual que el reenvío de 4 s, que funciona con la pantalla bloqueada.
//

import Foundation
import CoreLocation

final class RoutePlayer: ObservableObject {
    static let shared = RoutePlayer()

    static let tickInterval: TimeInterval = 1.0
    static let allowedMultipliers: [Double] = [1, 2, 5]
    /// Cada cuántos ticks se escribe un "route_tick" en el registro.
    static let logEveryTicks = 10

    enum EndReason: String {
        case finished, stopped, failed
    }

    @Published private(set) var isActive = false
    @Published private(set) var isPaused = false
    @Published private(set) var state: MotionState?
    @Published private(set) var multiplier: Double = 1
    @Published private(set) var plan: MotionPlan?
    /// Los envíos están fallando: el reloj sigue y se reintenta en cada tick.
    @Published private(set) var isReconnecting = false

    private var timer: Timer?
    /// Tiempo de plan acumulado antes del tramo actual (pausas o cambios de multiplicador).
    private var accumulatedPlanTime: TimeInterval = 0
    /// Inicio (reloj real) del tramo actual de reproducción.
    private var segmentStart = Date()
    private var tickCount = 0
    private var sendInFlight = false
    private var send: ((CLLocationCoordinate2D) -> Int32)?
    private var onFinish: ((CLLocationCoordinate2D) -> Void)?
    private var onFailure: ((Int32, CLLocationCoordinate2D?) -> Void)?
    private var lastSentCoordinate: CLLocationCoordinate2D?

    private init() {}

    var remainingTime: TimeInterval {
        guard let plan, let state else { return 0 }
        return max(0, plan.duration - state.elapsed) / max(multiplier, 1)
    }

    var remainingDistance: CLLocationDistance {
        guard let plan, let state else { return 0 }
        return max(0, plan.distance - state.distance)
    }

    // MARK: - Control

    /// Empieza a reproducir `plan`. El primer punto ya se ha enviado antes
    /// (MapSelectionView abre la sesión con él); aquí se sigue desde t = 0.
    /// `send` se ejecuta en LocationSimulationCommandQueue y devuelve el código.
    func start(
        plan: MotionPlan,
        send: @escaping (CLLocationCoordinate2D) -> Int32,
        onFinish: @escaping (CLLocationCoordinate2D) -> Void,
        onFailure: @escaping (Int32, CLLocationCoordinate2D?) -> Void
    ) {
        stopTimer()
        self.plan = plan
        self.send = send
        self.onFinish = onFinish
        self.onFailure = onFailure
        accumulatedPlanTime = 0
        segmentStart = Date()
        tickCount = 0
        sendInFlight = false
        lastSentCoordinate = plan.profile.points.first
        isPaused = false
        isActive = true
        state = plan.state(at: 0)

        DiagnosticLog.shared.log("route_start", [
            "mode": plan.profile.profile.mode.rawValue,
            "distance_m": Int(plan.distance),
            "duration_s": Int(plan.duration),
            "points": plan.profile.points.count,
            "multiplier": multiplier
        ])
        startTimer()
    }

    func pause() {
        guard isActive, !isPaused else { return }
        accumulatedPlanTime = currentPlanTime()
        isPaused = true
        stopTimer()
        DiagnosticLog.shared.log("route_pause", ["plan_t": Int(accumulatedPlanTime)])
    }

    func resume() {
        guard isActive, isPaused else { return }
        segmentStart = Date()
        isPaused = false
        DiagnosticLog.shared.log("route_resume", ["plan_t": Int(accumulatedPlanTime)])
        startTimer()
    }

    func setMultiplier(_ value: Double) {
        let newValue = Self.allowedMultipliers.contains(value) ? value : 1
        guard newValue != multiplier else { return }
        if isActive && !isPaused {
            accumulatedPlanTime = currentPlanTime()
            segmentStart = Date()
        }
        multiplier = newValue
        DiagnosticLog.shared.log("route_multiplier", ["value": newValue])
    }

    /// Sustituye el plan en marcha por otro de la misma ruta (p. ej. cuando
    /// llegan los límites de velocidad de OpenStreetMap). Sigue desde la misma
    /// distancia recorrida, con los tiempos del plan nuevo.
    func replacePlan(_ newPlan: MotionPlan) {
        guard isActive, let current = state else {
            plan = newPlan
            return
        }
        let distance = current.distance
        let distances = newPlan.profile.distances
        var lo = 0, hi = max(distances.count - 1, 0)
        while lo < hi {
            let mid = (lo + hi) / 2
            if distances[mid] < distance { lo = mid + 1 } else { hi = mid }
        }
        let newTime = newPlan.arrivalTimes.isEmpty ? 0 : newPlan.departureTimes[lo]
        let oldDuration = plan?.duration ?? 0
        plan = newPlan
        accumulatedPlanTime = newTime
        segmentStart = Date()
        state = newPlan.state(at: newTime)
        DiagnosticLog.shared.log("route_replan", [
            "s": Int(distance),
            "old_duration_s": Int(oldDuration),
            "new_duration_s": Int(newPlan.duration)
        ])
    }

    /// Para la reproducción sin llamar a onFinish/onFailure (lo pide el usuario).
    func stop() {
        guard isActive else { return }
        finish(reason: .stopped)
    }

    // MARK: - Reloj

    private func currentPlanTime() -> TimeInterval {
        guard !isPaused else { return accumulatedPlanTime }
        return accumulatedPlanTime + Date().timeIntervalSince(segmentStart) * multiplier
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isActive, !isPaused, let plan, let send else { return }
        if sendInFlight {
            // El envío anterior aún no ha vuelto: se salta este tick; el
            // siguiente calcula la posición para su hora real.
            DiagnosticLog.shared.log("route_tick", ["skipped": true])
            return
        }
        let planTime = currentPlanTime()
        let next = plan.state(at: planTime)
        let tickStarted = Date()
        sendInFlight = true
        tickCount += 1
        let shouldLog = tickCount % Self.logEveryTicks == 0

        LocationSimulationCommandQueue.shared.async { [weak self] in
            let code = send(next.coordinate)
            DispatchQueue.main.async {
                guard let self, self.isActive else { return }
                self.sendInFlight = false
                guard code == 0 else {
                    // Sin límite: no se para. El reloj sigue y, al reconectar,
                    // la posición salta a donde debería estar.
                    if !self.isReconnecting && code != SimulationHealth.throttledCode {
                        self.isReconnecting = true
                        DiagnosticLog.shared.log("route_reconnecting", [
                            "code": Int(code), "s": Int(self.state?.distance ?? 0)
                        ])
                    }
                    return
                }
                if self.isReconnecting {
                    self.isReconnecting = false
                    DiagnosticLog.shared.log("route_reconnected", ["s": Int(next.distance)])
                }
                self.lastSentCoordinate = next.coordinate
                self.state = next
                LocationSimulationSession.shared.updateCoordinate(next.coordinate)
                if shouldLog {
                    DiagnosticLog.shared.log("route_tick", [
                        "s": Int(next.distance),
                        "v_kmh": (next.speed * 3.6 * 10).rounded() / 10,
                        "plan_t": Int(next.elapsed),
                        "send_ms": Int(Date().timeIntervalSince(tickStarted) * 1000),
                        "dwelling": next.isDwelling
                    ])
                }
                if next.isFinished {
                    let callback = self.onFinish
                    self.finish(reason: .finished)
                    callback?(next.coordinate)
                }
            }
        }
    }

    private func finish(reason: EndReason, code: Int32? = nil) {
        stopTimer()
        TripHistoryStore.shared.routeEnded(finished: reason == .finished)
        var fields: [String: Any] = [
            "reason": reason.rawValue,
            "plan_t": Int(state?.elapsed ?? 0),
            "s": Int(state?.distance ?? 0)
        ]
        if let code { fields["code"] = Int(code) }
        DiagnosticLog.shared.log("route_end", fields)
        isActive = false
        isPaused = false
        isReconnecting = false
        sendInFlight = false
        send = nil
        onFinish = nil
        onFailure = nil
    }
}
