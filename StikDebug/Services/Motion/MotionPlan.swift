//
//  MotionPlan.swift
//  Spoof
//
//  Convierte el perfil de velocidad en una tabla de tiempos y responde
//  "¿dónde estoy a los t segundos?" (docs/FASE2_movimiento.md §4.6 y §5).
//
//  En cada tramo (≈5 m) el cambio de velocidad se hace con la aceleración o
//  el frenado del perfil y el resto del tramo va a velocidad constante:
//    acelerar: primero sube de v0 a v1 (a = acel), luego sigue a v1;
//    frenar:   primero sigue a v0, al final baja a v1 (a = −frenado).
//  Así el tiempo es exacto también cuando la velocidad de crucero es muy baja.
//

import Foundation
import CoreLocation

struct MotionState: Equatable {
    let coordinate: CLLocationCoordinate2D
    /// m/s
    let speed: CLLocationSpeed
    /// Grados desde el norte (0–360).
    let course: CLLocationDirection
    /// Distancia recorrida (m).
    let distance: CLLocationDistance
    /// Tiempo de plan transcurrido (s).
    let elapsed: TimeInterval
    /// 0…1
    let progress: Double
    /// Parado en una parada (bus).
    let isDwelling: Bool
    let isFinished: Bool

    static func == (lhs: MotionState, rhs: MotionState) -> Bool {
        lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.elapsed == rhs.elapsed
    }
}

/// Un tramo entre dos puntos: fase de velocidad constante y fase de cambio.
private struct MotionSegment {
    let v0: Double
    let v1: Double
    let length: Double
    /// Aceleración de la fase de cambio (positiva o negativa; 0 si no hay).
    let rate: Double
    /// Distancia y tiempo de la fase de cambio.
    let changeLength: Double
    let changeTime: Double
    /// Velocidad y tiempo de la fase constante.
    let cruiseSpeed: Double
    let cruiseTime: Double
    /// true: la fase de cambio va primero (acelerar); false: al final (frenar).
    let changeFirst: Bool

    var time: Double { changeTime + cruiseTime }

    init(v0: Double, v1: Double, length: Double, acceleration: Double, deceleration: Double, floorSpeed: Double) {
        self.v0 = v0; self.v1 = v1; self.length = length
        if abs(v1 - v0) < 1e-9 || length <= 0 {
            let v = max(v0, floorSpeed)
            rate = 0; changeLength = 0; changeTime = 0
            cruiseSpeed = v; cruiseTime = length > 0 ? length / v : 0
            changeFirst = true
            return
        }
        let accelerating = v1 > v0
        let r = accelerating ? acceleration : -deceleration
        var dc = abs(v1 * v1 - v0 * v0) / (2 * abs(r))
        if dc >= length || abs(r) < 1e-9 {
            // Todo el tramo es cambio de velocidad: aceleración uniforme exacta.
            dc = length
            let t = 2 * length / max(v0 + v1, 1e-9)
            rate = (v1 - v0) / t
            changeLength = length; changeTime = t
            cruiseSpeed = accelerating ? v1 : v0; cruiseTime = 0
        } else {
            rate = r
            changeLength = dc; changeTime = abs(v1 - v0) / abs(r)
            cruiseSpeed = accelerating ? v1 : v0
            cruiseTime = (length - dc) / max(cruiseSpeed, floorSpeed)
        }
        changeFirst = accelerating
    }

    /// Distancia recorrida y velocidad a los τ segundos de empezar el tramo.
    func position(at tau: Double) -> (distance: Double, speed: Double) {
        let t = min(max(tau, 0), time)
        if changeFirst {
            if t <= changeTime {
                return (min(length, v0 * t + 0.5 * rate * t * t), v0 + rate * t)
            }
            return (min(length, changeLength + cruiseSpeed * (t - changeTime)), cruiseSpeed)
        } else {
            if t <= cruiseTime {
                return (min(length, cruiseSpeed * t), cruiseSpeed)
            }
            let u = t - cruiseTime
            let start = length - changeLength
            return (min(length, start + v0 * u + 0.5 * rate * u * u), max(0, v0 + rate * u))
        }
    }
}

struct MotionPlan {
    let profile: SpeedProfile
    /// Hora (s desde la salida) de llegada a cada punto.
    let arrivalTimes: [TimeInterval]
    /// Hora de salida de cada punto (= llegada + parada).
    let departureTimes: [TimeInterval]
    private let segments: [MotionSegment]

    var duration: TimeInterval { arrivalTimes.last ?? 0 }
    var distance: CLLocationDistance { profile.totalDistance }
    var averageSpeed: CLLocationSpeed { duration > 0 ? distance / duration : 0 }
    var maximumSpeed: CLLocationSpeed { profile.speeds.max() ?? 0 }
    var stopCount: Int { profile.dwellTimes.filter { $0 > 0 }.count }

    init(profile: SpeedProfile) {
        self.profile = profile
        let count = profile.points.count
        let dynamics = profile.profile
        let floorSpeed = max(0.05, min(0.5, dynamics.maxSpeed))
        var segments: [MotionSegment] = []
        var arrival = [TimeInterval](repeating: 0, count: count)
        var departure = [TimeInterval](repeating: 0, count: count)
        for i in 0..<count {
            if i > 0 {
                let segment = MotionSegment(
                    v0: profile.speeds[i - 1], v1: profile.speeds[i],
                    length: profile.distances[i] - profile.distances[i - 1],
                    acceleration: dynamics.acceleration, deceleration: dynamics.deceleration,
                    floorSpeed: floorSpeed
                )
                segments.append(segment)
                arrival[i] = departure[i - 1] + segment.time
            }
            departure[i] = arrival[i] + profile.dwellTimes[i]
        }
        // El último punto no tiene parada.
        if count > 0 { departure[count - 1] = arrival[count - 1] }
        self.segments = segments
        self.arrivalTimes = arrival
        self.departureTimes = departure
    }

    /// Estado a los `time` segundos de plan desde la salida.
    func state(at time: TimeInterval) -> MotionState {
        let points = profile.points
        guard let first = points.first else {
            return MotionState(coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0), speed: 0,
                               course: 0, distance: 0, elapsed: 0, progress: 1, isDwelling: false, isFinished: true)
        }
        let count = points.count
        guard count > 1 else {
            return MotionState(coordinate: first, speed: 0, course: 0, distance: 0, elapsed: 0,
                               progress: 1, isDwelling: false, isFinished: true)
        }
        let t = max(0, time)
        if t >= duration {
            return MotionState(coordinate: points[count - 1], speed: 0,
                               course: course(from: points[count - 2], to: points[count - 1]),
                               distance: distance, elapsed: duration, progress: 1,
                               isDwelling: false, isFinished: true)
        }

        // Mayor i con llegada <= t.
        var lo = 0, hi = count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if arrivalTimes[mid] <= t { lo = mid } else { hi = mid - 1 }
        }
        let i = min(lo, count - 2)

        if t < departureTimes[i] {
            // Parado en el punto i.
            return MotionState(coordinate: points[i], speed: 0,
                               course: course(from: points[i], to: points[i + 1]),
                               distance: profile.distances[i], elapsed: t,
                               progress: profile.distances[i] / max(distance, 1),
                               isDwelling: true, isFinished: false)
        }

        let segment = segments[i]
        let (travelled, speed) = segment.position(at: t - departureTimes[i])
        let fraction = segment.length > 0 ? travelled / segment.length : 0
        let coordinate = SpeedPlanner.interpolate(points[i], points[i + 1], fraction: fraction)
        let s = profile.distances[i] + travelled

        return MotionState(coordinate: coordinate, speed: max(0, speed),
                           course: course(from: points[i], to: points[i + 1]),
                           distance: s, elapsed: t, progress: s / max(distance, 1),
                           isDwelling: false, isFinished: false)
    }

    /// Rumbo inicial de a a b, en grados (0 = norte).
    func course(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> CLLocationDirection {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }
}
