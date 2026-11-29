//
//  WidgetStateWriter.swift
//  Spoof
//
//  Escribe el estado de la simulación en el App Group (state.json) para los
//  widgets y les pide recargar (Fase 3, paso 2).
//
//  - Activar, detener, pausar, cambiar de punto o perder la conexión:
//    escribe y recarga al momento.
//  - Progreso de la ruta (1 Hz): escribe cada 2 s y recarga como mucho una
//    vez por minuto. WidgetKit limita las recargas (presupuesto diario); más
//    a menudo las ignoraría. El tiempo activo avanza solo en el widget.
//

import Combine
import CoreLocation
import Foundation
import WidgetKit

final class WidgetStateWriter {
    static let shared = WidgetStateWriter()

    static let writeInterval: TimeInterval = 2
    static let progressReloadInterval: TimeInterval = 60
    /// Puntos máximos de la ruta guardada para el mapa del widget grande.
    static let maxPathPoints = 150

    private var state = SpoofSharedState()
    private var cancellables = Set<AnyCancellable>()
    private var lastWrite: Date = .distantPast
    private var lastReload: Date = .distantPast
    private var pendingWrite: DispatchWorkItem?
    private let geocoder = CLGeocoder()
    private var geocodedCoordinate: CLLocationCoordinate2D?
    private var started = false

    private init() {}

    /// Se llama una vez desde AppBootstrapper.configure().
    func start() {
        guard !started else { return }
        started = true
        LiveActivityManager.shared.endStaleActivities()
        guard AppGroup.containerURL != nil else {
            DiagnosticLog.shared.log("widget", ["step": "no_app_group"])
            return
        }
        DiagnosticLog.shared.log("widget", ["step": "start", "group": AppGroup.identifier ?? ""])

        let session = LocationSimulationSession.shared
        let player = RoutePlayer.shared

        session.$isActive.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.simulationActiveChanged(active) }
            .store(in: &cancellables)

        session.$coordinate.receive(on: DispatchQueue.main)
            .sink { [weak self] coordinate in self?.coordinateChanged(coordinate) }
            .store(in: &cancellables)

        player.$isActive.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.routeActiveChanged(active) }
            .store(in: &cancellables)

        player.$state.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.routeProgressChanged() }
            .store(in: &cancellables)

        player.$isPaused.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] paused in
                guard let self, self.state.mode == .route else { return }
                self.state.isPaused = paused
                self.commit(reload: true)
            }
            .store(in: &cancellables)

        SimulationHealth.shared.$state.receive(on: DispatchQueue.main)
            .sink { [weak self] health in
                guard let self else { return }
                let connected: Bool
                switch health {
                case .reconnecting, .lost: connected = false
                default: connected = true
                }
                guard connected != self.state.isConnected else { return }
                self.state.isConnected = connected
                self.commit(reload: true)
            }
            .store(in: &cancellables)

        TripHistoryStore.shared.$entries.receive(on: DispatchQueue.main)
            .sink { [weak self] entries in self?.historyChanged(entries) }
            .store(in: &cancellables)
    }

    /// Cada envío correcto al servicio DVT (desde simulate_location).
    func noteSend(code: Int32) {
        guard code == 0 else { return }
        DispatchQueue.main.async {
            guard self.state.isActive else { return }
            self.state.sendCount += 1
            self.commit(reload: false)
        }
    }

    // MARK: - Cambios

    private func simulationActiveChanged(_ active: Bool) {
        if active {
            state.isActive = true
            state.startTime = Date()
            state.sendCount = 0
            state.isConnected = true
            if state.mode == nil { state.mode = .fixed }
        } else {
            let recent = state.recentPlaces
            state = SpoofSharedState()
            state.recentPlaces = recent
            geocoder.cancelGeocode()
            geocodedCoordinate = nil
        }
        commit(reload: true)
    }

    private func coordinateChanged(_ coordinate: CLLocationCoordinate2D?) {
        guard state.isActive, let coordinate else { return }
        let moved = state.coordinate.map { Self.distance($0, coordinate) > 30 } ?? true
        state.latitude = coordinate.latitude
        state.longitude = coordinate.longitude
        guard state.mode == .fixed else { return }
        if moved {
            state.locationName = nil
            resolveName(for: coordinate)
            commit(reload: true)
        }
    }

    private func routeActiveChanged(_ active: Bool) {
        guard state.isActive || active else { return }
        if active {
            state.mode = .route
            state.startTime = Date()
            state.isPaused = RoutePlayer.shared.isPaused
            state.routePath = simplifiedPath(LocationSimulationSession.shared.routeCoordinates ?? [])
            applyRouteTitles()
            routeProgressChanged(force: true)
        } else {
            // La ruta ha terminado o se ha parado: se queda en el destino (punto fijo).
            state.mode = .fixed
            state.routeOrigin = nil
            state.routeDestination = nil
            state.routeProgress = nil
            state.routeSpeed = nil
            state.routeETA = nil
            state.routeDistanceRemaining = nil
            state.transportMode = nil
            state.isPaused = nil
            state.routePath = nil
            state.locationName = nil
            if let coordinate = state.coordinate { resolveName(for: coordinate) }
            commit(reload: true)
        }
    }

    private func routeProgressChanged(force: Bool = false) {
        let player = RoutePlayer.shared
        guard state.mode == .route, let motion = player.state, let plan = player.plan else { return }
        state.latitude = motion.coordinate.latitude
        state.longitude = motion.coordinate.longitude
        state.routeProgress = motion.progress
        state.routeSpeed = motion.speed * 3.6
        state.routeDistanceRemaining = max(0, plan.distance - motion.distance) / 1000
        let remaining = max(0, plan.duration - motion.elapsed) / max(player.multiplier, 1)
        state.routeETA = player.isPaused ? nil : Date().addingTimeInterval(remaining)
        if state.routePath == nil {
            state.routePath = simplifiedPath(LocationSimulationSession.shared.routeCoordinates ?? [])
        }
        let reload = force || Date().timeIntervalSince(lastReload) >= Self.progressReloadInterval
        commit(reload: reload, throttleWrite: !force)
    }

    private func historyChanged(_ entries: [TripHistoryEntry]) {
        var places: [SpoofPlace] = []
        for entry in entries where entry.kind == .point {
            let place = SpoofPlace(name: entry.title, latitude: entry.start.latitude, longitude: entry.start.longitude)
            if places.contains(where: { Self.distance($0.coordinate, place.coordinate) < 30 }) { continue }
            places.append(place)
            if places.count == 3 { break }
        }
        let titlesChanged = state.mode == .route && state.routeDestination == nil
        guard places != state.recentPlaces || titlesChanged else { return }
        state.recentPlaces = places
        if titlesChanged { applyRouteTitles() }
        commit(reload: !state.isActive || titlesChanged)
    }

    // MARK: - Interno

    private func applyRouteTitles() {
        guard let entry = TripHistoryStore.shared.entries.first(where: { $0.kind == .route && $0.outcome == .inProgress }) else { return }
        state.routeOrigin = entry.start.title
        state.routeDestination = entry.end?.title
        state.transportMode = entry.mode
        state.locationName = entry.title
    }

    private func resolveName(for coordinate: CLLocationCoordinate2D) {
        geocoder.cancelGeocode()
        geocodedCoordinate = coordinate
        geocoder.reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) { [weak self] placemarks, _ in
            guard let self, let placemark = placemarks?.first else { return }
            var seen = Set<String>()
            let name = [placemark.name, placemark.locality].compactMap { $0 }
                .filter { seen.insert($0).inserted }
                .joined(separator: ", ")
            DispatchQueue.main.async {
                guard self.state.isActive, self.state.mode == .fixed, !name.isEmpty,
                      let current = self.state.coordinate, Self.distance(current, coordinate) < 30 else { return }
                self.state.locationName = name
                self.commit(reload: true)
            }
        }
    }

    /// Escribe el JSON y, si toca, recarga los widgets.
    private func commit(reload: Bool, throttleWrite: Bool = false) {
        state.updatedAt = Date()
        LiveActivityManager.shared.sync(state)
        if throttleWrite && !reload && Date().timeIntervalSince(lastWrite) < Self.writeInterval {
            scheduleDeferredWrite()
            return
        }
        pendingWrite?.cancel()
        pendingWrite = nil
        lastWrite = Date()
        SpoofSharedStore.write(state)
        if reload {
            lastReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func scheduleDeferredWrite() {
        guard pendingWrite == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWrite = nil
            self.lastWrite = Date()
            SpoofSharedStore.write(self.state)
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.writeInterval, execute: work)
    }

    private func simplifiedPath(_ coordinates: [CLLocationCoordinate2D]) -> [[Double]]? {
        guard coordinates.count > 1 else { return nil }
        let step = max(1, Int((Double(coordinates.count) / Double(Self.maxPathPoints)).rounded(.up)))
        var points = stride(from: 0, to: coordinates.count, by: step).map { coordinates[$0] }
        if let last = coordinates.last, points.last.map({ Self.distance($0, last) > 1 }) ?? true {
            points.append(last)
        }
        return points.map { [($0.latitude * 1e5).rounded() / 1e5, ($0.longitude * 1e5).rounded() / 1e5] }
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
