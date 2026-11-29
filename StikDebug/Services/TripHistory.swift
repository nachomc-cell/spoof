//
//  TripHistory.swift
//  Spoof
//
//  Historial automático de viajes (Fase 2, punto 10): cada punto simulado y
//  cada ruta, con fecha, modo, distancia, duración y cómo terminó.
//  Últimos 50, en UserDefaults.
//

import Foundation
import CoreLocation

struct TripHistoryEntry: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case point, route }
    enum Outcome: String, Codable { case inProgress, finished, stopped }

    var id = UUID()
    var kind: Kind
    var date: Date
    var title: String
    var start: ScheduledEndpoint
    var end: ScheduledEndpoint?
    var mode: String?
    var customKmh: Double?
    var customBase: String?
    var distance: CLLocationDistance?
    var plannedDuration: TimeInterval?
    var actualDuration: TimeInterval?
    var outcome: Outcome?

    var transportMode: TransportMode? { mode.flatMap(TransportMode.init(rawValue:)) }
}

final class TripHistoryStore: ObservableObject {
    static let shared = TripHistoryStore()
    static let limit = 50
    private static let key = "tripHistory"

    @Published private(set) var entries: [TripHistoryEntry] = []
    private var currentRouteID: UUID?
    private let geocoder = CLGeocoder()

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([TripHistoryEntry].self, from: data) {
            // Una ruta que quedó "en curso" al cerrarse la app se da por parada.
            entries = decoded.map { entry in
                var e = entry
                if e.outcome == .inProgress { e.outcome = .stopped }
                return e
            }
        }
    }

    // MARK: - Registro

    /// Punto simulado. Si el último es el mismo punto (<30 m) de hace menos de
    /// 10 min, solo se actualiza la hora.
    func pointSimulated(_ coordinate: CLLocationCoordinate2D, title: String?) {
        DispatchQueue.main.async {
            if let first = self.entries.first, first.kind == .point,
               Date().timeIntervalSince(first.date) < 600,
               CLLocation(latitude: first.start.latitude, longitude: first.start.longitude)
                   .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) < 30 {
                self.entries[0].date = Date()
                self.save()
                return
            }
            let fallback = String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
            let entry = TripHistoryEntry(
                kind: .point, date: Date(), title: title ?? fallback,
                start: ScheduledEndpoint(title: title ?? fallback, latitude: coordinate.latitude, longitude: coordinate.longitude)
            )
            self.insert(entry)
            if title == nil { self.resolveName(for: entry.id, coordinate: coordinate) }
        }
    }

    func routeStarted(start: ScheduledEndpoint, end: ScheduledEndpoint, mode: String,
                      customKmh: Double?, customBase: String?, distance: CLLocationDistance, plannedDuration: TimeInterval) {
        DispatchQueue.main.async {
            let entry = TripHistoryEntry(
                kind: .route, date: Date(), title: "\(start.title) → \(end.title)",
                start: start, end: end, mode: mode, customKmh: customKmh, customBase: customBase,
                distance: distance, plannedDuration: plannedDuration, outcome: .inProgress
            )
            self.currentRouteID = entry.id
            self.insert(entry)
        }
    }

    func routeEnded(finished: Bool) {
        DispatchQueue.main.async {
            guard let id = self.currentRouteID,
                  let index = self.entries.firstIndex(where: { $0.id == id }) else { return }
            self.entries[index].outcome = finished ? .finished : .stopped
            let duration = Date().timeIntervalSince(self.entries[index].date)
            self.entries[index].actualDuration = duration
            if finished, let end = self.entries[index].end {
                NotificationManager.shared.routeCompleted(
                    origin: self.entries[index].start.title, destination: end.title, duration: duration)
            }
            self.currentRouteID = nil
            self.save()
        }
    }

    // MARK: - Edición

    func remove(atOffsets offsets: IndexSet) {
        entries.remove(atOffsets: offsets)
        save()
    }

    func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        entries.removeAll()
        save()
    }

    // MARK: - Interno

    private func insert(_ entry: TripHistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    private func resolveName(for id: UUID, coordinate: CLLocationCoordinate2D) {
        geocoder.reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) { [weak self] placemarks, _ in
            guard let self, let placemark = placemarks?.first else { return }
            let name = [placemark.name, placemark.locality].compactMap { $0 }.removingDuplicates().joined(separator: ", ")
            guard !name.isEmpty else { return }
            DispatchQueue.main.async {
                guard let index = self.entries.firstIndex(where: { $0.id == id }) else { return }
                self.entries[index].title = name
                self.entries[index].start = ScheduledEndpoint(title: name, latitude: coordinate.latitude, longitude: coordinate.longitude)
                self.save()
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

private extension Array where Element == String {
    func removingDuplicates() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
