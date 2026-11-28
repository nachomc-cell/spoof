//
//  SpeedPlanner.swift
//  Spoof
//
//  Calcula la velocidad en cada punto de una ruta (docs/FASE2_movimiento.md §4):
//
//    1. Remuestreo cada 5 m.
//    2. Velocidad máxima por punto: crucero del perfil (o límite de vía × factor),
//       tope, variación natural y reducción en curvas  v = √(a_lat · R).
//    3. Paradas (bus): vmax = 0 y tiempo de parada.
//    4. Dos pasadas: hacia delante (aceleración) y hacia atrás (frenado),
//       saliendo y llegando a 0.
//
//  Cálculo puro (Foundation + CoreLocation): se prueba en el Mac con
//  tools/test_motion.swift.
//

import Foundation
import CoreLocation

/// Resultado del planificador: un punto cada ~5 m con su velocidad.
struct SpeedProfile {
    let points: [CLLocationCoordinate2D]
    /// Distancia acumulada desde la salida (m).
    let distances: [CLLocationDistance]
    /// Velocidad máxima permitida en cada punto (antes de aceleración/frenado).
    let maxSpeeds: [CLLocationSpeed]
    /// Velocidad final en cada punto (m/s).
    let speeds: [CLLocationSpeed]
    /// Radio de curvatura estimado (m); .infinity en recta.
    let curveRadii: [Double]
    /// Tiempo parado en cada punto (s); 0 salvo paradas de bus.
    let dwellTimes: [TimeInterval]
    let profile: TransportProfile
    /// Diagnóstico: límite de vía recibido en cada punto (nil = sin dato).
    let receivedLimits: [CLLocationSpeed?]
    /// Diagnóstico: crucero aplicado (límite × factor, o alternativa) y
    /// velocidad máxima por curva en cada punto (.infinity = sin curva).
    let cruiseSpeeds: [CLLocationSpeed]
    let curveSpeeds: [CLLocationSpeed]
    /// Diagnóstico: velocidad usada cuando no hay límite de vía.
    let fallbackCruise: CLLocationSpeed

    /// Qué limita la velocidad máxima en cada punto.
    enum Limiter: String { case roadLimit, fallback, profileCruise, profileMax, curve, stop }

    func limiter(at i: Int) -> Limiter {
        if dwellTimes[i] > 0 { return .stop }
        let curve = curveSpeeds[i]
        let cruise = min(cruiseSpeeds[i], profile.maxSpeed)
        if curve < cruise - 1e-6 { return .curve }
        if cruiseSpeeds[i] > profile.maxSpeed + 1e-6 { return .profileMax }
        if profile.speedLimitFactor != nil {
            return receivedLimits[i] != nil ? .roadLimit : .fallback
        }
        return .profileCruise
    }

    /// Resumen para el registro: puntos con límite, qué limita, etc.
    func diagnosticSummary() -> [String: Any] {
        let n = points.count
        var counts: [String: Int] = [:]
        for i in 0..<n { counts[limiter(at: i).rawValue, default: 0] += 1 }
        let withLimit = receivedLimits.compactMap { $0 }
        let distinct = Set(withLimit.map { Int(($0 * 3.6).rounded()) }).sorted()
        return [
            "points": n,
            "with_limit": withLimit.count,
            "without_limit": n - withLimit.count,
            "limits_kmh": distinct,
            "fallback_kmh": (fallbackCruise * 3.6 * 10).rounded() / 10,
            "limited_by": counts,
            "max_kmh": ((speeds.max() ?? 0) * 3.6 * 10).rounded() / 10
        ]
    }

    var totalDistance: CLLocationDistance { distances.last ?? 0 }
}

enum SpeedPlanner {
    static let resampleSpacing: CLLocationDistance = 5
    /// Distancias a cada lado para estimar el radio de curvatura. Se usa el
    /// menor radio de las dos: la ventana corta capta los giros cerrados
    /// (cruces) y la larga, las curvas amplias.
    static let curvatureHalfWindows: [CLLocationDistance] = [7.5, 15]
    /// La reducción en curva se extiende ±10 m.
    static let curveSmoothingHalfWindow: CLLocationDistance = 10
    /// Las paradas no se ponen a menos de esto de la salida o la llegada.
    static let stopMarginFromEnds: CLLocationDistance = 100

    /// - Parameters:
    ///   - coordinates: geometría de la ruta (cualquier separación).
    ///   - profile: perfil de transporte.
    ///   - appleAverageSpeed: distancia / tiempo estimado de MapKit, para los
    ///     tramos sin límite de vía conocido (coche y bus).
    ///   - speedLimit: límite de la vía para un tramo (m/s), o nil si no se conoce.
    ///   - seed: semilla de la variación natural (reproducible en pruebas).
    static func plan(
        coordinates: [CLLocationCoordinate2D],
        profile: TransportProfile,
        appleAverageSpeed: CLLocationSpeed? = nil,
        speedLimit: ((CLLocationCoordinate2D, CLLocationCoordinate2D) -> CLLocationSpeed?)? = nil,
        seed: UInt64 = UInt64.random(in: 1...UInt64.max)
    ) -> SpeedProfile {
        let points = resample(coordinates, spacing: resampleSpacing)
        let count = points.count
        guard count >= 2 else {
            return SpeedProfile(points: points, distances: Array(repeating: 0, count: count),
                                maxSpeeds: Array(repeating: 0, count: count),
                                speeds: Array(repeating: 0, count: count),
                                curveRadii: Array(repeating: .infinity, count: count),
                                dwellTimes: Array(repeating: 0, count: count), profile: profile,
                                receivedLimits: Array(repeating: nil, count: count),
                                cruiseSpeeds: Array(repeating: 0, count: count),
                                curveSpeeds: Array(repeating: .infinity, count: count),
                                fallbackCruise: profile.cruiseSpeed)
        }

        let distances = cumulativeDistances(points)
        let floorSpeed = min(0.5, profile.maxSpeed)

        // 1. Crucero por punto (límite de vía o crucero del perfil) con variación.
        var rng = SplitMix64(seed: seed)
        let phase1 = Double(rng.next() % 10_000) / 10_000 * 2 * .pi
        let phase2 = Double(rng.next() % 10_000) / 10_000 * 2 * .pi
        let fallbackCruise = (appleAverageSpeed.map { $0 > 0 ? $0 : profile.cruiseSpeed } ?? profile.cruiseSpeed)
            * profile.fallbackSpeedFactor

        var maxSpeeds = [CLLocationSpeed](repeating: 0, count: count)
        var receivedLimits = [CLLocationSpeed?](repeating: nil, count: count)
        var cruiseSpeeds = [CLLocationSpeed](repeating: 0, count: count)
        for i in 0..<count {
            var cruise: CLLocationSpeed
            if let factor = profile.speedLimitFactor {
                let j = min(i, count - 2)
                if let limit = speedLimit?(points[j], points[j + 1]), limit > 0 {
                    receivedLimits[i] = limit
                    cruise = limit * factor
                } else {
                    cruise = fallbackCruise
                }
            } else {
                cruise = profile.cruiseSpeed
            }
            if profile.naturalVariation > 0 {
                let s = distances[i]
                let wave = 0.6 * sin(2 * .pi * s / 180 + phase1) + 0.4 * sin(2 * .pi * s / 67 + phase2)
                cruise *= 1 + profile.naturalVariation * wave
            }
            cruiseSpeeds[i] = cruise
            maxSpeeds[i] = max(floorSpeed, min(cruise, profile.maxSpeed))
        }

        // 2. Curvas.
        var radii = [Double](repeating: .infinity, count: count)
        for window in curvatureHalfWindows {
            let estimate = curvatureRadii(points: points, distances: distances, halfWindow: window)
            for i in 0..<count { radii[i] = min(radii[i], estimate[i]) }
        }
        var curveSpeedsOut = [CLLocationSpeed](repeating: .infinity, count: count)
        if let lateral = profile.lateralAcceleration {
            var curveSpeeds = radii.map { radius -> CLLocationSpeed in
                radius.isFinite ? max(profile.minCurveSpeed, (lateral * radius).squareRoot()) : .infinity
            }
            curveSpeeds = windowedMinimum(curveSpeeds, distances: distances, halfWindow: curveSmoothingHalfWindow)
            curveSpeedsOut = curveSpeeds
            for i in 0..<count {
                maxSpeeds[i] = max(floorSpeed, min(maxSpeeds[i], curveSpeeds[i]))
            }
        }

        // 3. Paradas.
        var dwell = [TimeInterval](repeating: 0, count: count)
        if let spacing = profile.stopSpacing, spacing > 0 {
            let total = distances[count - 1]
            var target = spacing
            var index = 0
            while target < total - stopMarginFromEnds {
                if target >= stopMarginFromEnds {
                    while index < count - 1 && distances[index] < target { index += 1 }
                    maxSpeeds[index] = 0
                    dwell[index] = profile.stopDwell
                }
                target += spacing
            }
        }

        // 4. Aceleración (hacia delante) y frenado (hacia atrás).
        var speeds = maxSpeeds
        speeds[0] = 0
        for i in 0..<(count - 1) {
            let ds = distances[i + 1] - distances[i]
            let reachable = (speeds[i] * speeds[i] + 2 * profile.acceleration * ds).squareRoot()
            speeds[i + 1] = min(speeds[i + 1], reachable)
        }
        speeds[count - 1] = 0
        for i in stride(from: count - 2, through: 0, by: -1) {
            let ds = distances[i + 1] - distances[i]
            let reachable = (speeds[i + 1] * speeds[i + 1] + 2 * profile.deceleration * ds).squareRoot()
            speeds[i] = min(speeds[i], reachable)
        }

        return SpeedProfile(points: points, distances: distances, maxSpeeds: maxSpeeds,
                            speeds: speeds, curveRadii: radii, dwellTimes: dwell, profile: profile,
                            receivedLimits: receivedLimits, cruiseSpeeds: cruiseSpeeds,
                            curveSpeeds: curveSpeedsOut, fallbackCruise: fallbackCruise)
    }

    // MARK: - Geometría

    /// Puntos equiespaciados a lo largo de la polilínea (incluye el último).
    static func resample(_ coordinates: [CLLocationCoordinate2D], spacing: CLLocationDistance) -> [CLLocationCoordinate2D] {
        guard let first = coordinates.first else { return [] }
        var result = [first]
        var carried: CLLocationDistance = 0   // distancia recorrida desde el último punto emitido
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            let length = distance(a, b)
            guard length > 0 else { continue }
            var position = spacing - carried
            while position <= length {
                result.append(interpolate(a, b, fraction: position / length))
                position += spacing
            }
            carried = length - (position - spacing)
        }
        if let last = coordinates.last, let tail = result.last, distance(tail, last) > 0.5 {
            result.append(last)
        }
        return result
    }

    static func cumulativeDistances(_ points: [CLLocationCoordinate2D]) -> [CLLocationDistance] {
        var distances = [CLLocationDistance](repeating: 0, count: points.count)
        for i in 1..<max(points.count, 1) {
            distances[i] = distances[i - 1] + distance(points[i - 1], points[i])
        }
        return distances
    }

    /// Radio de la circunferencia por (punto −w, punto, punto +w).
    static func curvatureRadii(points: [CLLocationCoordinate2D], distances: [CLLocationDistance], halfWindow: CLLocationDistance) -> [Double] {
        let count = points.count
        var radii = [Double](repeating: .infinity, count: count)
        var back = 0
        var ahead = 0
        for i in 0..<count {
            while back < i && distances[i] - distances[back + 1] >= halfWindow { back += 1 }
            if ahead < i { ahead = i }
            while ahead < count - 1 && distances[ahead] - distances[i] < halfWindow { ahead += 1 }
            guard back < i, ahead > i,
                  distances[i] - distances[back] >= halfWindow * 0.5,
                  distances[ahead] - distances[i] >= halfWindow * 0.5 else { continue }
            radii[i] = circumradius(points[back], points[i], points[ahead])
        }
        return radii
    }

    static func circumradius(_ p1: CLLocationCoordinate2D, _ p2: CLLocationCoordinate2D, _ p3: CLLocationCoordinate2D) -> Double {
        // Plano local en metros centrado en p2.
        let (x1, y1) = localMeters(p1, origin: p2)
        let (x3, y3) = localMeters(p3, origin: p2)
        let a = hypot(x1, y1)
        let b = hypot(x3, y3)
        let c = hypot(x3 - x1, y3 - y1)
        let doubleArea = abs(x1 * y3 - x3 * y1)
        guard doubleArea > 1e-6 else { return .infinity }
        return (a * b * c) / (2 * doubleArea)
    }

    static func windowedMinimum(_ values: [Double], distances: [CLLocationDistance], halfWindow: CLLocationDistance) -> [Double] {
        var result = values
        for i in 0..<values.count where values[i].isFinite {
            var j = i - 1
            while j >= 0 && distances[i] - distances[j] <= halfWindow {
                result[j] = min(result[j], values[i]); j -= 1
            }
            j = i + 1
            while j < values.count && distances[j] - distances[i] <= halfWindow {
                result[j] = min(result[j], values[i]); j += 1
            }
        }
        return result
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func interpolate(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, fraction: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * fraction,
            longitude: a.longitude + (b.longitude - a.longitude) * fraction
        )
    }

    static func localMeters(_ p: CLLocationCoordinate2D, origin: CLLocationCoordinate2D) -> (Double, Double) {
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLon = 111_320.0 * cos(origin.latitude * .pi / 180)
        return ((p.longitude - origin.longitude) * metersPerDegreeLon,
                (p.latitude - origin.latitude) * metersPerDegreeLat)
    }
}

/// Generador pseudoaleatorio pequeño y reproducible (para las fases de la variación).
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
