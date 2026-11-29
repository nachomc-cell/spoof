//
//  StatusProvider.swift
//  SpoofWidget
//
//  Lee el estado del App Group y prepara las entradas del widget.
//
//  La app pide recargar en cada cambio (activar, detener, progreso de ruta
//  como mucho una vez por minuto). Entre recargas, el tiempo activo avanza
//  con entradas de minuto en minuto.
//

import WidgetKit
import UIKit

struct StatusEntry: TimelineEntry {
    let date: Date
    let state: SpoofSharedState
    let map: UIImage?

    static let placeholder = StatusEntry(date: Date(), state: .inactive, map: nil)
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        Task {
            let state = SpoofSharedStore.read()
            let map = await Self.map(for: state, family: context.family, size: context.displaySize)
            completion(StatusEntry(date: Date(), state: state, map: map))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        Task {
            let state = SpoofSharedStore.read()
            let map = await Self.map(for: state, family: context.family, size: context.displaySize)
            let now = Date()
            if state.isActive {
                let entries = (0..<30).map { minute in
                    StatusEntry(date: now.addingTimeInterval(Double(minute) * 60), state: state, map: map)
                }
                completion(Timeline(entries: entries, policy: .atEnd))
            } else {
                completion(Timeline(entries: [StatusEntry(date: now, state: state, map: map)], policy: .never))
            }
        }
    }

    private static func map(for state: SpoofSharedState, family: WidgetFamily, size: CGSize) async -> UIImage? {
        let mapSize: CGSize
        switch family {
        case .systemMedium:
            guard state.isActive, state.mode == .fixed else { return nil }
            mapSize = CGSize(width: size.height, height: size.height)
        case .systemLarge:
            mapSize = CGSize(width: size.width, height: (size.height * 0.5).rounded())
        default:
            return nil
        }
        guard mapSize.width > 0, mapSize.height > 0 else { return nil }

        if state.isActive, state.mode == .route {
            let path = state.routeCoordinates
            let marker: MapSnapshotCache.Marker = state.coordinate.map { .position($0) } ?? .none
            if path.count > 1 {
                return await MapSnapshotCache.routeMap(path: path, size: mapSize, marker: marker)
            }
        }
        if state.isActive, let coordinate = state.coordinate {
            return await MapSnapshotCache.pointMap(center: coordinate, meters: 1200, size: mapSize, marker: .pin(coordinate))
        }
        // Inactivo: última ubicación usada o España.
        if let last = state.recentPlaces.first {
            return await MapSnapshotCache.pointMap(center: last.coordinate, meters: 2500, size: mapSize, marker: .pin(last.coordinate))
        }
        return await MapSnapshotCache.pointMap(center: MapSnapshotCache.spain, meters: 1_100_000, size: mapSize, marker: .none)
    }
}
