//
//  LiveActivityManager.swift
//  Spoof
//
//  Inicia, actualiza y termina la Live Activity (Fase 3, paso 3) a partir
//  del mismo estado que se comparte con los widgets (WidgetStateWriter).
//
//  - Se inicia al activar la simulación (iOS solo deja iniciarla con la app
//    en primer plano; si no, se reintenta al volver a ella).
//  - Ruta: se actualiza en cada tick del RoutePlayer (1 Hz) si algo cambió.
//    Punto fijo: solo cuando cambia el nombre o la conexión; el tiempo
//    activo lo cuenta la propia vista.
//  - Se termina al detener la simulación, y al arrancar se cierran las que
//    quedasen de una ejecución anterior.
//

import ActivityKit
import Foundation
import UIKit

final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private var activity: Activity<SpoofActivityAttributes>?
    private var lastContent: SpoofActivityAttributes.ContentState?
    private var lastUpdate: Date = .distantPast
    private var latestState: SpoofSharedState?
    private var requestFailed = false

    private init() {
        // Si iOS no dejó iniciarla (app en segundo plano), se intenta al volver.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.requestFailed, let state = self.latestState else { return }
            self.requestFailed = false
            self.sync(state)
        }
    }

    /// Al arrancar: cierra las Live Activities huérfanas (la app se cerró
    /// con una simulación activa).
    func endStaleActivities() {
        let stale = Activity<SpoofActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        DiagnosticLog.shared.log("live_activity", ["step": "end_stale", "count": stale.count])
        Task {
            for activity in stale {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Llamado en cada cambio del estado compartido (hilo principal).
    func sync(_ state: SpoofSharedState) {
        latestState = state
        guard state.isActive else {
            end()
            return
        }
        guard let content = Self.content(from: state) else { return }
        if activity == nil {
            start(content)
            return
        }
        guard content != lastContent else { return }
        // Cambios de modo, conexión o pausa: al momento. Progreso: como mucho 1/s.
        let important = lastContent.map {
            $0.mode != content.mode || $0.isConnected != content.isConnected
                || $0.isPaused != content.isPaused || $0.locationName != content.locationName
        } ?? true
        guard important || Date().timeIntervalSince(lastUpdate) >= 1 else { return }
        update(content)
    }

    // MARK: - Interno

    private func start(_ content: SpoofActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            DiagnosticLog.shared.log("live_activity", ["step": "disabled"])
            return
        }
        do {
            activity = try Activity.request(
                attributes: SpoofActivityAttributes(),
                content: ActivityContent(state: content, staleDate: nil),
                pushType: nil
            )
            lastContent = content
            lastUpdate = Date()
            requestFailed = false
            DiagnosticLog.shared.log("live_activity", ["step": "start", "mode": content.mode.rawValue])
        } catch {
            requestFailed = true
            DiagnosticLog.shared.log("live_activity", ["step": "start_failed", "error": error.localizedDescription])
        }
    }

    private func update(_ content: SpoofActivityAttributes.ContentState) {
        guard let activity else { return }
        lastContent = content
        lastUpdate = Date()
        Task {
            await activity.update(ActivityContent(state: content, staleDate: nil))
        }
    }

    private func end() {
        requestFailed = false
        latestState = nil
        guard let current = activity else { return }
        activity = nil
        lastContent = nil
        DiagnosticLog.shared.log("live_activity", ["step": "end"])
        Task {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func content(from state: SpoofSharedState) -> SpoofActivityAttributes.ContentState? {
        let start = state.startTime ?? Date()
        let mode: SimulationMode = state.mode == .route ? .route : .fixed
        let fallbackName = state.coordinate.map { String(format: "%.5f, %.5f", $0.latitude, $0.longitude) } ?? "Ubicación simulada"
        return SpoofActivityAttributes.ContentState(
            mode: mode,
            locationName: state.locationName ?? fallbackName,
            elapsedSeconds: max(0, Int(Date().timeIntervalSince(start))),
            isConnected: state.isConnected,
            routeOrigin: mode == .route ? state.routeOrigin : nil,
            routeDestination: mode == .route ? state.routeDestination : nil,
            // Redondeos: así no se actualiza por cambios invisibles.
            speedKmh: mode == .route ? state.routeSpeed.map { $0.rounded() } : nil,
            etaDate: mode == .route ? state.routeETA.map { Date(timeIntervalSinceReferenceDate: ($0.timeIntervalSinceReferenceDate / 10).rounded() * 10) } : nil,
            distanceRemainingKm: mode == .route ? state.routeDistanceRemaining.map { ($0 * 10).rounded() / 10 } : nil,
            progress: mode == .route ? state.routeProgress.map { ($0 * 1000).rounded() / 1000 } : nil,
            transportMode: mode == .route ? state.transportMode : nil,
            isPaused: mode == .route ? state.isPaused : nil,
            startDate: start
        )
    }
}
