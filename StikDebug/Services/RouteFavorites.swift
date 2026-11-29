//
//  RouteFavorites.swift
//  Spoof
//
//  Rutas favoritas (Fase 2, punto 10): origen, destino y modo de transporte.
//  Se guardan en UserDefaults junto a los lugares favoritos (locationBookmarks).
//

import Foundation
import CoreLocation

struct RouteFavorite: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var start: ScheduledEndpoint
    var end: ScheduledEndpoint
    var mode: String
    /// Solo para el modo Personalizado.
    var customKmh: Double?
    var customBase: String?
    var createdAt = Date()

    var transportMode: TransportMode { TransportMode(rawValue: mode) ?? .car }

    /// Misma ruta: mismos extremos (a menos de 30 m) y mismo modo.
    func matches(start otherStart: CLLocationCoordinate2D, end otherEnd: CLLocationCoordinate2D, mode otherMode: String) -> Bool {
        mode == otherMode
            && Self.close(start.coordinate, otherStart)
            && Self.close(end.coordinate, otherEnd)
    }

    private static func close(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) < 30
    }
}

final class RouteFavoritesStore: ObservableObject {
    static let shared = RouteFavoritesStore()
    private static let key = "routeFavorites"

    @Published private(set) var favorites: [RouteFavorite] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([RouteFavorite].self, from: data) {
            favorites = decoded
        }
    }

    func favorite(start: CLLocationCoordinate2D, end: CLLocationCoordinate2D, mode: String) -> RouteFavorite? {
        favorites.first { $0.matches(start: start, end: end, mode: mode) }
    }

    func add(_ favorite: RouteFavorite) {
        favorites.insert(favorite, at: 0)
        save()
    }

    func remove(id: UUID) {
        favorites.removeAll { $0.id == id }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        favorites.remove(atOffsets: offsets)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
