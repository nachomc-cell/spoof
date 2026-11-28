//
//  TransportProfile.swift
//  Spoof
//
//  Perfiles de movimiento por modo de transporte (Fase 2, docs/FASE2_movimiento.md §3).
//  Solo datos: el cálculo está en SpeedPlanner y MotionPlan.
//
//  Unidades: velocidades en m/s, aceleraciones en m/s², distancias en m.
//

import Foundation
import CoreLocation
import MapKit

enum TransportMode: String, CaseIterable, Identifiable, Codable {
    case walk, bike, car, bus, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Andar"
        case .bike: return "Bici"
        case .car: return "Coche"
        case .bus: return "Bus"
        case .custom: return "Personalizado"
        }
    }

    var systemImage: String {
        switch self {
        case .walk: return "figure.walk"
        case .bike: return "bicycle"
        case .car: return "car.fill"
        case .bus: return "bus.fill"
        case .custom: return "speedometer"
        }
    }
}

struct TransportProfile: Equatable {
    /// Rango permitido para el modo Personalizado.
    static let customSpeedRangeKmh: ClosedRange<Double> = 1...300

    var mode: TransportMode
    /// Modo del que salen la ruta y la dinámica (para Personalizado; en el
    /// resto coincide con `mode`).
    var baseMode: TransportMode

    /// Tipo de ruta de MapKit y alternativa si no devuelve ninguna.
    var routeTransportType: MKDirectionsTransportType
    var fallbackTransportType: MKDirectionsTransportType?

    /// Velocidad de crucero cuando no manda el límite de la vía.
    var cruiseSpeed: CLLocationSpeed
    /// Tope absoluto.
    var maxSpeed: CLLocationSpeed
    /// Si no es nil, la velocidad de crucero es límite_de_vía × factor
    /// (coche y bus). Sin límite conocido se usa la media de Apple × fallbackSpeedFactor.
    var speedLimitFactor: Double?
    var fallbackSpeedFactor: Double

    var acceleration: Double
    var deceleration: Double
    /// nil = las curvas no limitan (andar).
    var lateralAcceleration: Double?
    var minCurveSpeed: CLLocationSpeed

    /// Oscilación suave de la velocidad de crucero (0.08 = ±8 %).
    var naturalVariation: Double

    /// Paradas (bus): separación y tiempo parado. nil = sin paradas.
    var stopSpacing: CLLocationDistance?
    var stopDwell: TimeInterval

    // MARK: - Perfiles

    static func preset(_ mode: TransportMode) -> TransportProfile {
        switch mode {
        case .walk:
            return TransportProfile(
                mode: .walk, baseMode: .walk,
                routeTransportType: .walking, fallbackTransportType: nil,
                cruiseSpeed: 1.4, maxSpeed: 1.8,
                speedLimitFactor: nil, fallbackSpeedFactor: 1,
                acceleration: 0.5, deceleration: 0.7,
                lateralAcceleration: nil, minCurveSpeed: 1.0,
                naturalVariation: 0.08,
                stopSpacing: nil, stopDwell: 0
            )
        case .bike:
            return TransportProfile(
                mode: .bike, baseMode: .bike,
                routeTransportType: .cycling, fallbackTransportType: .walking,
                cruiseSpeed: 4.5, maxSpeed: 7.0,
                speedLimitFactor: nil, fallbackSpeedFactor: 1,
                acceleration: 0.8, deceleration: 1.5,
                lateralAcceleration: 2.0, minCurveSpeed: 2.5,
                naturalVariation: 0.06,
                stopSpacing: nil, stopDwell: 0
            )
        case .car:
            return TransportProfile(
                mode: .car, baseMode: .car,
                routeTransportType: .automobile, fallbackTransportType: nil,
                cruiseSpeed: 13.4, maxSpeed: 33.0,
                speedLimitFactor: 0.95, fallbackSpeedFactor: 1.0,
                acceleration: 2.0, deceleration: 3.0,
                lateralAcceleration: 3.0, minCurveSpeed: 4.0,
                naturalVariation: 0.03,
                stopSpacing: nil, stopDwell: 0
            )
        case .bus:
            return TransportProfile(
                mode: .bus, baseMode: .bus,
                routeTransportType: .automobile, fallbackTransportType: nil,
                cruiseSpeed: 11.0, maxSpeed: 22.0,
                speedLimitFactor: 0.85, fallbackSpeedFactor: 0.8,
                acceleration: 1.0, deceleration: 1.3,
                lateralAcceleration: 1.5, minCurveSpeed: 3.0,
                naturalVariation: 0.03,
                stopSpacing: nil, stopDwell: 20
            )
        case .custom:
            return custom(speedKmh: 50, base: .car)
        }
    }

    /// Personalizado: velocidad fija (1–300 km/h) con la ruta y la dinámica
    /// del modo base. No usa límites de vía ni variación natural.
    static func custom(speedKmh: Double, base: TransportMode) -> TransportProfile {
        let baseMode: TransportMode = (base == .custom) ? .car : base
        var profile = preset(baseMode)
        let kmh = min(max(speedKmh, customSpeedRangeKmh.lowerBound), customSpeedRangeKmh.upperBound)
        let speed = kmh / 3.6
        profile.mode = .custom
        profile.baseMode = baseMode
        profile.cruiseSpeed = speed
        profile.maxSpeed = speed
        profile.speedLimitFactor = nil
        profile.naturalVariation = 0
        profile.stopSpacing = nil
        // Las curvas no deben frenar por debajo de la velocidad elegida si
        // esta es menor que la mínima en curva del modo base.
        profile.minCurveSpeed = min(profile.minCurveSpeed, speed)
        return profile
    }

    /// Bus: activa o desactiva las paradas (cada ~400 m, 20 s).
    func withBusStops(_ enabled: Bool, spacing: CLLocationDistance = 400) -> TransportProfile {
        var copy = self
        copy.stopSpacing = enabled ? spacing : nil
        return copy
    }
}
