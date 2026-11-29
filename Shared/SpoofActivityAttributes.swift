//
//  SpoofActivityAttributes.swift
//  Spoof (app y SpoofWidget)
//
//  Datos de la Live Activity (Fase 3, paso 3). La app la inicia, actualiza
//  y termina (LiveActivityManager); la extensión SpoofWidget la dibuja
//  (SpoofLiveActivity).
//

import ActivityKit
import Foundation

enum SimulationMode: String, Codable, Hashable {
    case fixed, route
}

struct SpoofActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var mode: SimulationMode
        var locationName: String
        /// Segundos desde el inicio (en la vista el tiempo avanza solo con
        /// startDate; esto queda como dato en cada actualización).
        var elapsedSeconds: Int
        var isConnected: Bool
        // Solo ruta:
        var routeOrigin: String?
        var routeDestination: String?
        var speedKmh: Double?
        var etaDate: Date?
        var distanceRemainingKm: Double?
        /// 0.0 – 1.0
        var progress: Double?
        /// "car", "walk", "bike", "bus", "custom"
        var transportMode: String?
        var isPaused: Bool?
        /// Inicio de esta fase (punto o ruta): el contador parte de aquí.
        var startDate: Date
    }
}
