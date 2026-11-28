//
//  diag_route.swift
//  Diagnóstico en el Mac de la planificación de una ruta REAL, igual que la app:
//  MKDirections (coche) → muestreo cada 10 m → límites de OpenStreetMap
//  (Overpass) → SpeedPlanner (perfil Coche).
//
//  Uso:
//    tools/diag_route.sh LAT1 LON1 LAT2 LON2
//    tools/diag_route.sh                      (Valencia → Sagunto por autopista)
//
//  Imprime cada ~500 m: límite recibido, velocidad de crucero, radio de
//  curva, velocidad máxima por curva, velocidad final y qué la limita.
//

import Foundation
import CoreLocation
import MapKit

func sampled(_ coordinates: [CLLocationCoordinate2D], every target: CLLocationDistance) -> [CLLocationCoordinate2D] {
    guard coordinates.count > 1 else { return coordinates }
    var out = [coordinates[0]]
    for (a, b) in zip(coordinates, coordinates.dropFirst()) {
        let d = SpeedPlanner.distance(a, b)
        let n = max(1, Int(ceil(d / target)))
        for k in 1...n { out.append(SpeedPlanner.interpolate(a, b, fraction: Double(k) / Double(n))) }
    }
    return out
}

func kmh(_ v: Double) -> String { v.isFinite ? String(format: "%5.0f", v * 3.6) : "    ∞" }

@main
struct DiagRoute {
    static func main() async {
        let args = CommandLine.arguments.dropFirst().compactMap(Double.init)
        let (lat1, lon1, lat2, lon2) = args.count == 4
            ? (args[0], args[1], args[2], args[3])
            : (39.4936, -0.3680, 39.6790, -0.2733)

        let request = MKDirections.Request()
        request.source = MKMapItem(location: CLLocation(latitude: lat1, longitude: lon1), address: nil)
        request.destination = MKMapItem(location: CLLocation(latitude: lat2, longitude: lon2), address: nil)
        request.transportType = .automobile

        let route: MKRoute
        do {
            guard let r = try await MKDirections(request: request).calculate().routes.first else {
                print("Sin ruta"); exit(1)
            }
            route = r
        } catch {
            print("MKDirections falló: \(error.localizedDescription)"); exit(1)
        }

        var raw = [CLLocationCoordinate2D](repeating: .init(), count: route.polyline.pointCount)
        route.polyline.getCoordinates(&raw, range: NSRange(location: 0, length: raw.count))
        let appleAverage = route.expectedTravelTime > 0 ? route.distance / route.expectedTravelTime : 13.4
        print(String(format: "RUTA  %.1f km · Apple %.0f min · media Apple %@ km/h · %d vértices",
                     route.distance / 1000, route.expectedTravelTime / 60, kmh(appleAverage), raw.count))

        let coords = sampled(raw, every: 10)

        let (ways, report) = await SpeedLimitFetcher.fetch(along: coords)
        print("OSM  ", report.logFields)

        let profile = SpeedPlanner.plan(
            coordinates: coords, profile: .preset(.car), appleAverageSpeed: appleAverage,
            speedLimit: ways.isEmpty ? nil : { a, b in nearestSpeedLimit(forSegmentFrom: a, to: b, using: ways) },
            seed: 1
        )
        let plan = MotionPlan(profile: profile)
        print(String(format: "PLAN  %.0f min · media %@ km/h · máxima %@ km/h", plan.duration / 60,
                     kmh(plan.averageSpeed), kmh(plan.maximumSpeed)))
        print("RESUMEN", profile.diagnosticSummary())

        print("\n   km  límite crucero   R(m)  curva  final  limita")
        var next = 0.0
        for i in 0..<profile.points.count where profile.distances[i] >= next {
            let r = profile.curveRadii[i]
            print(String(format: "%5.1f  %@  %@  %6@  %@  %@  %@",
                         profile.distances[i] / 1000,
                         profile.receivedLimits[i].map(kmh) ?? "    —",
                         kmh(profile.cruiseSpeeds[i]),
                         r.isFinite ? String(format: "%.0f", r) : "∞",
                         kmh(profile.curveSpeeds[i]),
                         kmh(profile.speeds[i]),
                         profile.limiter(at: i).rawValue))
            next += 500
        }
    }
}
