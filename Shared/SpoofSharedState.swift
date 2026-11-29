//
//  SpoofSharedState.swift
//  Spoof (app y SpoofWidget)
//
//  Estado de la simulación que la app escribe en el App Group y leen los
//  widgets (y, más adelante, la Live Activity). Un JSON: state.json.
//

import Foundation
import CoreLocation

struct SpoofPlace: Codable, Hashable {
    var name: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct SpoofSharedState: Codable, Equatable {
    enum Mode: String, Codable { case fixed, route }

    var isActive = false
    var mode: Mode?
    var locationName: String?
    var latitude: Double?
    var longitude: Double?
    var startTime: Date?

    // Solo ruta
    var routeOrigin: String?
    var routeDestination: String?
    /// 0…1
    var routeProgress: Double?
    /// km/h
    var routeSpeed: Double?
    var routeETA: Date?
    /// km
    var routeDistanceRemaining: Double?
    /// "walk", "bike", "car", "bus", "custom"
    var transportMode: String?
    var isPaused: Bool?
    /// Ruta simplificada para el mapa del widget grande: [[lat, lon], …]
    var routePath: [[Double]]?

    // Estadísticas
    /// Envíos correctos al servicio DVT en esta simulación.
    var sendCount = 0
    /// Último envío correcto (la conexión DVT funciona).
    var isConnected = true

    // Inactivo
    /// Últimos puntos usados (máx. 3), el primero es el más reciente.
    var recentPlaces: [SpoofPlace] = []

    var updatedAt = Date()

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var routeCoordinates: [CLLocationCoordinate2D] {
        (routePath ?? []).compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
    }

    static let inactive = SpoofSharedState()
}

enum SpoofSharedStore {
    private static let fileName = "state.json"

    private static var fileURL: URL? {
        AppGroup.containerURL?.appendingPathComponent(fileName)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func read() -> SpoofSharedState {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let state = try? decoder.decode(SpoofSharedState.self, from: data) else {
            return .inactive
        }
        return state
    }

    /// true si se pudo escribir (hay App Group).
    @discardableResult
    static func write(_ state: SpoofSharedState) -> Bool {
        guard let url = fileURL, let data = try? encoder.encode(state) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    // MARK: - Acciones pendientes (intents que abren la app)

    private static let pendingKey = "pendingAction"

    static func setPendingAction(_ action: String) {
        AppGroup.defaults?.set(action, forKey: pendingKey)
    }

    /// Devuelve y borra la acción pendiente.
    static func takePendingAction() -> String? {
        guard let defaults = AppGroup.defaults, let action = defaults.string(forKey: pendingKey) else { return nil }
        defaults.removeObject(forKey: pendingKey)
        return action
    }
}

extension Notification.Name {
    /// Detener la simulación (widget, Live Activity). La atiende MapSelectionView.
    static let stopSimulationRequested = Notification.Name("StopSimulationRequested")
    /// Pausar o reanudar la ruta en curso.
    static let togglePauseRequested = Notification.Name("TogglePauseRequested")
    /// Una acción de un intent o de un enlace del widget que abre la app.
    static let spoofAppActionRequested = Notification.Name("SpoofAppActionRequested")
}

/// Enlaces del widget: wpx://widget/<acción>
enum SpoofWidgetLink {
    static let scheme = "wpx"
    static let host = "widget"

    static func url(_ action: String, place: SpoofPlace? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + action
        if let place {
            components.queryItems = [
                URLQueryItem(name: "lat", value: String(place.latitude)),
                URLQueryItem(name: "lon", value: String(place.longitude)),
                URLQueryItem(name: "name", value: place.name)
            ]
        }
        return components.url!
    }

    static let map = url("map")
    static let route = url("route")
    static let favorites = url("favorites")
    static let newRoute = url("new-route")
    static let last = url("last")
}
