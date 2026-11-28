//
//  test_motion.swift
//  Prueba en el Mac del núcleo de movimiento (sin iPhone).
//
//  Uso:
//    tools/test_motion.sh
//  (compila este archivo junto con StikDebug/Services/Motion/*.swift y lo ejecuta)
//
//  Construye rutas sintéticas en metros (recta, giro de 90°, rotonda, ruta
//  larga con paradas), calcula el plan con cada perfil, imprime ETA, velocidad
//  media/máxima y la velocidad por tramos, y comprueba las reglas:
//    - sale y llega a 0;
//    - nunca supera la velocidad máxima de cada punto;
//    - respeta la aceleración y el frenado del perfil;
//    - state(at:) avanza de forma monótona y termina en el destino.
//

import Foundation
import CoreLocation

// MARK: - Rutas sintéticas (plano local alrededor de Valencia)

let origin = CLLocationCoordinate2D(latitude: 39.4699, longitude: -0.3763)

func coord(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
    let metersPerDegreeLat = 111_320.0
    let metersPerDegreeLon = 111_320.0 * cos(origin.latitude * .pi / 180)
    return CLLocationCoordinate2D(latitude: origin.latitude + y / metersPerDegreeLat,
                                  longitude: origin.longitude + x / metersPerDegreeLon)
}

func straight(_ length: Double) -> [CLLocationCoordinate2D] {
    [coord(0, 0), coord(length, 0)]
}

/// Recta, giro de 90° con radio r, recta.
func rightTurn(approach: Double, radius r: Double, exit: Double) -> [CLLocationCoordinate2D] {
    var pts = [coord(0, 0), coord(approach, 0)]
    for k in 1...18 {
        let a = Double(k) / 18 * (.pi / 2)
        pts.append(coord(approach + r * sin(a), -r + r * cos(a)))
    }
    pts.append(coord(approach + r, -r - exit))
    return pts
}

/// Entrada, 3/4 de rotonda de radio r, salida.
func roundabout(approach: Double, radius r: Double, exit: Double) -> [CLLocationCoordinate2D] {
    var pts = [coord(0, 0), coord(approach, 0)]
    let cx = approach, cy = r
    for k in 1...36 {
        let a = -Double.pi / 2 + Double(k) / 36 * (1.5 * .pi)
        pts.append(coord(cx + r * cos(a), cy + r * sin(a)))
    }
    let last = pts.last!
    let (lx, ly) = SpeedPlanner.localMeters(last, origin: origin)
    pts.append(coord(lx - exit, ly))
    return pts
}

// MARK: - Comprobaciones

var failures = 0

func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("    ✗ " + message)
    }
}

func kmh(_ v: Double) -> String { String(format: "%5.1f km/h", v * 3.6) }

func duration(_ t: Double) -> String {
    let s = Int(t.rounded())
    return s >= 60 ? String(format: "%dm %02ds", s / 60, s % 60) : "\(s)s"
}

func validate(_ plan: MotionPlan) {
    let p = plan.profile
    let prof = p.profile
    let n = p.points.count
    check(p.speeds.first == 0, "no sale desde 0")
    check(p.speeds.last == 0, "no llega a 0")
    for i in 0..<n {
        check(p.speeds[i] <= p.maxSpeeds[i] + 1e-9, "supera vmax en el punto \(i)")
        check(p.speeds[i] <= prof.maxSpeed + 1e-9, "supera el tope del perfil en el punto \(i)")
    }
    for i in 0..<(n - 1) {
        let ds = p.distances[i + 1] - p.distances[i]
        let dv2 = p.speeds[i + 1] * p.speeds[i + 1] - p.speeds[i] * p.speeds[i]
        check(dv2 <= 2 * prof.acceleration * ds + 1e-6, "acelera de más entre \(i) y \(i + 1)")
        check(-dv2 <= 2 * prof.deceleration * ds + 1e-6, "frena de más entre \(i) y \(i + 1)")
    }
    // Reproducción a 1 Hz: distancia monótona, sin saltos imposibles, termina en destino.
    var lastDistance = -1.0
    var t = 0.0
    while t <= plan.duration + 1 {
        let st = plan.state(at: t)
        check(st.distance >= lastDistance - 1e-6, "retrocede a los \(t) s")
        if lastDistance >= 0 {
            check(st.distance - lastDistance <= prof.maxSpeed * 1.0 + 0.5, "salto imposible a los \(t) s")
        }
        lastDistance = st.distance
        t += 1
    }
    let end = plan.state(at: plan.duration + 5)
    check(end.isFinished, "no termina")
    check(abs(end.distance - plan.distance) < 0.01, "no llega al final")
    check(SpeedPlanner.distance(end.coordinate, p.points.last!) < 0.5, "la coordenada final no es el destino")
}

func report(_ name: String, coordinates: [CLLocationCoordinate2D], profile: TransportProfile,
            appleAverage: Double? = nil, limit: Double? = nil, every: Double = 50) {
    let speedProfile = SpeedPlanner.plan(
        coordinates: coordinates, profile: profile, appleAverageSpeed: appleAverage,
        speedLimit: limit.map { l in { _, _ in l } }, seed: 42
    )
    let plan = MotionPlan(profile: speedProfile)
    print("\n▶︎ \(name) — \(profile.mode.title)\(profile.stopSpacing != nil ? " con paradas" : "")")
    print(String(format: "  distancia %.0f m · duración %@ · media %@ · máxima %@ · paradas %d",
                 plan.distance, duration(plan.duration), kmh(plan.averageSpeed), kmh(plan.maximumSpeed), plan.stopCount))
    if let minR = speedProfile.curveRadii.filter({ $0.isFinite }).min() {
        let i = speedProfile.curveRadii.firstIndex(of: minR)!
        print(String(format: "  curva más cerrada: R ≈ %.1f m → vmax %@", minR, kmh(speedProfile.maxSpeeds[i])))
    }
    var line = "  velocidad cada \(Int(every)) m:"
    var next = 0.0
    for i in 0..<speedProfile.points.count where speedProfile.distances[i] >= next {
        line += " " + String(format: "%.0f", speedProfile.speeds[i] * 3.6)
        next += every
    }
    print(line + " km/h")
    let before = failures
    validate(plan)
    print(failures == before ? "  ✓ comprobaciones OK" : "  ✗ \(failures - before) fallos")
}

// MARK: - Main

@main
struct TestMotion {
    static func main() {
        print("Prueba del núcleo de movimiento de Spoof")

        // 1. Recta de 1 km con cada perfil (coche con límite 50 km/h).
        report("Recta 1 km", coordinates: straight(1000), profile: .preset(.walk), every: 100)
        report("Recta 1 km", coordinates: straight(1000), profile: .preset(.bike), every: 100)
        report("Recta 1 km", coordinates: straight(1000), profile: .preset(.car), limit: 50 / 3.6, every: 100)
        report("Recta 1 km", coordinates: straight(1000), profile: .preset(.bus), limit: 50 / 3.6, every: 100)

        // 2. Giro de 90° (R = 10 m) entre dos rectas de 200 m.
        report("Giro de 90°", coordinates: rightTurn(approach: 200, radius: 10, exit: 200),
               profile: .preset(.car), limit: 50 / 3.6, every: 25)
        report("Giro de 90°", coordinates: rightTurn(approach: 200, radius: 10, exit: 200),
               profile: .preset(.bike), every: 25)

        // 3. Rotonda (R = 15 m, 3/4 de vuelta).
        report("Rotonda", coordinates: roundabout(approach: 150, radius: 15, exit: 150),
               profile: .preset(.car), limit: 50 / 3.6, every: 25)

        // 4. Coche en vía rápida sin límite conocido (media de Apple 90 km/h).
        report("Recta 5 km sin límite", coordinates: straight(5000), profile: .preset(.car),
               appleAverage: 90 / 3.6, every: 500)

        // 5. Bus con paradas en 2 km.
        report("Recta 2 km", coordinates: straight(2000), profile: TransportProfile.preset(.bus).withBusStops(true),
               limit: 50 / 3.6, every: 100)

        // 6. Personalizado: 300 km/h en 20 km (dinámica de coche) y 1 km/h en 30 m.
        report("Recta 20 km", coordinates: straight(20_000), profile: .custom(speedKmh: 300, base: .car), every: 2000)
        report("Recta 30 m", coordinates: straight(30), profile: .custom(speedKmh: 1, base: .walk), every: 10)

        // 7. Rango de Personalizado.
        check(TransportProfile.custom(speedKmh: 999, base: .car).maxSpeed <= 300 / 3.6 + 1e-9, "no limita a 300 km/h")
        check(TransportProfile.custom(speedKmh: 0, base: .car).maxSpeed >= 1 / 3.6 - 1e-9, "no limita a 1 km/h")

        print(failures == 0 ? "\nTODO OK" : "\n\(failures) FALLOS")
        exit(failures == 0 ? 0 : 1)
    }
}
