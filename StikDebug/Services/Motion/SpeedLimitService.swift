//
//  SpeedLimitService.swift
//  Spoof
//
//  Límites de velocidad de OpenStreetMap (Overpass) para el planificador.
//  Movido desde MapSelectionView.swift (heredado de StikDebug) para poder
//  usarlo y diagnosticarlo fuera de la vista (tools/diag_route.swift).
//

import Foundation
import CoreLocation
import MapKit

struct OpenStreetMapWay {
    let geometry: [CLLocationCoordinate2D]
    let speedLimitMetersPerSecond: CLLocationSpeed
    /// Clase de vía (highway=…).
    var highway: String = ""
    /// true si el límite no viene de maxspeed sino de la clase de vía.
    var isInferred: Bool = false
}

enum OpenStreetMapSpeedLimitService {
    static let endpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    static let copyrightURL = URL(string: "https://www.openstreetmap.org/copyright")!
    static let boundingBoxPaddingDegrees = 0.0015
    static let nearestWayThreshold: CLLocationDistance = 40
}

struct OverpassResponse: Decodable {
    let elements: [Element]
    /// Overpass avisa aquí de errores de ejecución (p. ej. timeout) con HTTP 200.
    let remark: String?

    struct Element: Decodable {
        let tags: [String: String]?
        let geometry: [Coordinate]?
    }

    struct Coordinate: Decodable {
        let lat: Double
        let lon: Double
    }
}

func distanceFromPoint(
    _ point: MKMapPoint,
    toSegmentFrom start: MKMapPoint,
    to end: MKMapPoint
) -> CLLocationDistance {
    let dx = end.x - start.x
    let dy = end.y - start.y

    guard dx != 0 || dy != 0 else {
        return point.distance(to: start)
    }

    let projection = max(0, min(1, ((point.x - start.x) * dx + (point.y - start.y) * dy) / ((dx * dx) + (dy * dy))))
    let projectedPoint = MKMapPoint(
        x: start.x + (dx * projection),
        y: start.y + (dy * projection)
    )
    return point.distance(to: projectedPoint)
}

func parseSpeedLimitMetersPerSecond(from rawValue: String) -> CLLocationSpeed? {
    let normalized = rawValue
        .lowercased()
        .split(separator: ";")
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    guard !normalized.isEmpty else { return nil }
    guard normalized != "none",
          normalized != "signals",
          normalized != "implicit",
          normalized != "walk" else {
        return nil
    }

    let scanner = Scanner(string: normalized)
    guard let numericValue = scanner.scanDouble() else {
        // Límites implícitos por país: "ES:urban", "ES:rural", "ES:motorway"…
        return implicitSpeedLimit(normalized)
    }

    if normalized.contains("mph") {
        return numericValue * 0.44704
    }
    if normalized.contains("knot") {
        return numericValue * 0.514444
    }

    return numericValue / 3.6
}

/// Límites implícitos ("xx:urban", "xx:rural", "xx:motorway"…). Valores
/// generales de España, aproximados [SUPOSICIÓN]: autopista/autovía 120,
/// convencional 90, urbano 50, zona 30, residencial 20.
func implicitSpeedLimit(_ code: String) -> CLLocationSpeed? {
    let kind = code.split(separator: ":").last.map(String.init) ?? code
    let kmh: Double?
    switch kind {
    case "motorway": kmh = 120
    case "trunk", "expressway": kmh = 100
    case "rural": kmh = 90
    case "urban": kmh = 50
    case "zone30", "zone:30": kmh = 30
    case "living_street", "pedestrian": kmh = 20
    default: kmh = nil
    }
    return kmh.map { $0 / 3.6 }
}

/// Límite por defecto según la clase de vía cuando no hay maxspeed
/// (valores generales de España, aproximados [SUPOSICIÓN]).
func defaultSpeedLimit(forHighway highway: String) -> CLLocationSpeed? {
    let kmh: Double?
    switch highway {
    case "motorway": kmh = 120
    case "trunk": kmh = 100
    case "primary", "secondary": kmh = 90
    case "tertiary": kmh = 70
    case "motorway_link", "trunk_link": kmh = 60
    case "primary_link", "secondary_link", "tertiary_link", "unclassified", "road": kmh = 50
    case "residential": kmh = 30
    case "living_street", "service": kmh = 20
    default: kmh = nil
    }
    return kmh.map { $0 / 3.6 }
}

func speedLimitMetersPerSecond(from tags: [String: String]) -> CLLocationSpeed? {
    if let maxspeed = tags["maxspeed"],
       let parsed = parseSpeedLimitMetersPerSecond(from: maxspeed) {
        return parsed
    }

    let directionalValues = [
        tags["maxspeed:forward"],
        tags["maxspeed:backward"]
    ]
        .compactMap { $0 }
        .compactMap(parseSpeedLimitMetersPerSecond(from:))

    guard !directionalValues.isEmpty else { return nil }
    return directionalValues.min()
}

func overpassQuery(for coordinates: [CLLocationCoordinate2D]) -> String? {
    guard let first = coordinates.first else { return nil }

    var minLatitude = first.latitude
    var maxLatitude = first.latitude
    var minLongitude = first.longitude
    var maxLongitude = first.longitude

    for coordinate in coordinates.dropFirst() {
        minLatitude = min(minLatitude, coordinate.latitude)
        maxLatitude = max(maxLatitude, coordinate.latitude)
        minLongitude = min(minLongitude, coordinate.longitude)
        maxLongitude = max(maxLongitude, coordinate.longitude)
    }

    let padding = OpenStreetMapSpeedLimitService.boundingBoxPaddingDegrees
    let south = minLatitude - padding
    let west = minLongitude - padding
    let north = maxLatitude + padding
    let east = maxLongitude + padding

    let bbox = String(format: "%.6f,%.6f,%.6f,%.6f", south, west, north, east)

    return """
    [out:json][timeout:20];
    (
      way(\(bbox))[highway][maxspeed];
      way(\(bbox))[highway]["maxspeed:forward"];
      way(\(bbox))[highway]["maxspeed:backward"];
    );
    out tags geom;
    """
}

func fetchOpenStreetMapWays(for coordinates: [CLLocationCoordinate2D]) async throws -> [OpenStreetMapWay] {
    guard let query = overpassQuery(for: coordinates) else { return [] }

    var components = URLComponents(url: OpenStreetMapSpeedLimitService.endpoint, resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "data", value: query)]
    guard let url = components?.url else { return [] }

    let (data, response) = try await URLSession.shared.data(from: url)

    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
        throw NSError(
            domain: "OpenStreetMapSpeedLimits",
            code: httpResponse.statusCode,
            userInfo: [NSLocalizedDescriptionKey: "Overpass devolvió HTTP \(httpResponse.statusCode)."]
        )
    }

    let decoded = try JSONDecoder().decode(OverpassResponse.self, from: data)
    return decoded.elements.compactMap { element in
        guard let tags = element.tags,
              let speedLimit = speedLimitMetersPerSecond(from: tags),
              let geometry = element.geometry?.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }),
              geometry.count > 1 else {
            return nil
        }

        return OpenStreetMapWay(
            geometry: geometry,
            speedLimitMetersPerSecond: speedLimit
        )
    }
}

func nearestSpeedLimit(
    forSegmentFrom start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    using ways: [OpenStreetMapWay]
) -> CLLocationSpeed? {
    let midpoint = MKMapPoint(SpeedPlanner.interpolate(start, end, fraction: 0.5))
    var bestMatch: (speed: CLLocationSpeed, distance: CLLocationDistance)?

    for way in ways {
        for (wayStart, wayEnd) in zip(way.geometry, way.geometry.dropFirst()) {
            let candidateDistance = distanceFromPoint(
                midpoint,
                toSegmentFrom: MKMapPoint(wayStart),
                to: MKMapPoint(wayEnd)
            )

            if bestMatch == nil || candidateDistance < bestMatch!.distance {
                bestMatch = (way.speedLimitMetersPerSecond, candidateDistance)
            }
        }
    }

    guard let bestMatch,
          bestMatch.distance <= OpenStreetMapSpeedLimitService.nearestWayThreshold else {
        return nil
    }

    return bestMatch.speed
}



// MARK: - Consulta por pasillo, con reintentos y diagnóstico

/// Resultado de la descarga de límites, para el registro.
struct SpeedLimitFetchReport {
    var chunks = 0
    var chunksFailed = 0
    var requests = 0
    var ways = 0
    var inferredWays = 0
    var milliseconds = 0
    var errors: [String] = []

    var succeeded: Bool { chunks > 0 && chunksFailed == 0 }

    var logFields: [String: Any] {
        [
            "osm_chunks": chunks,
            "osm_chunks_failed": chunksFailed,
            "osm_requests": requests,
            "osm_ways": ways,
            "osm_inferred": inferredWays,
            "osm_ms": milliseconds,
            "osm_errors": Array(errors.prefix(6))
        ]
    }
}

enum SpeedLimitFetcher {
    /// Servidores públicos de Overpass, en orden de preferencia.
    static let endpoints = [
        URL(string: "https://overpass-api.de/api/interpreter")!,
        URL(string: "https://overpass.kumi.systems/api/interpreter")!,
        URL(string: "https://maps.mail.ru/osm/tools/overpass/api/interpreter")!
    ]
    /// Intentos por tramo: (servidor, espera previa en s).
    static let attempts: [(endpoint: Int, delay: Double)] = [(0, 0), (1, 1), (0, 3), (2, 5)]
    static let corridorRadius = 30
    static let pointSpacing: CLLocationDistance = 60
    static let pointsPerChunk = 120
    static let requestTimeout: TimeInterval = 15
    /// Tiempo máximo total; lo que no llegue a tiempo usa la velocidad alternativa.
    static let totalBudget: TimeInterval = 120
    /// Tramos en paralelo (Overpass permite pocas consultas simultáneas por IP).
    static let parallelChunks = 2
    static let drivableHighways = "motorway|motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|tertiary_link|unclassified|residential|living_street|service|road"

    private struct ChunkResult {
        var ways: [OpenStreetMapWay]?
        var requests = 0
        var errors: [String] = []
    }

    /// Descarga las vías a menos de 30 m de la ruta, por tramos de ~7 km.
    /// Nunca lanza: lo que falle queda en el informe y esos tramos usan la
    /// velocidad alternativa del planificador.
    static func fetch(along coordinates: [CLLocationCoordinate2D]) async -> ([OpenStreetMapWay], SpeedLimitFetchReport) {
        var report = SpeedLimitFetchReport()
        let started = Date()
        let deadline = started.addingTimeInterval(totalBudget)
        let thinned = thin(coordinates, spacing: pointSpacing)
        guard thinned.count > 1 else { return ([], report) }

        var chunks: [[CLLocationCoordinate2D]] = []
        var index = 0
        while index < thinned.count - 1 {
            let end = min(index + pointsPerChunk, thinned.count - 1)
            chunks.append(Array(thinned[index...end]))
            index = end
        }
        report.chunks = chunks.count

        var ways: [OpenStreetMapWay] = []
        var batchStart = 0
        while batchStart < chunks.count {
            let batch = Array(chunks[batchStart..<min(batchStart + parallelChunks, chunks.count)])
            let results = await withTaskGroup(of: ChunkResult.self) { group -> [ChunkResult] in
                for chunk in batch {
                    group.addTask { await fetchChunk(chunk, deadline: deadline) }
                }
                var collected: [ChunkResult] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for result in results {
                report.requests += result.requests
                report.errors.append(contentsOf: result.errors)
                if let chunkWays = result.ways {
                    ways.append(contentsOf: chunkWays)
                } else {
                    report.chunksFailed += 1
                }
            }
            batchStart += parallelChunks
        }
        report.ways = ways.count
        report.inferredWays = ways.filter(\.isInferred).count
        report.milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        return (ways, report)
    }

    private static func fetchChunk(_ points: [CLLocationCoordinate2D], deadline: Date) async -> ChunkResult {
        var result = ChunkResult()
        let polyline = points.map { String(format: "%.6f,%.6f", $0.latitude, $0.longitude) }.joined(separator: ",")
        let query = """
        [out:json][timeout:\(Int(requestTimeout))];
        way(around:\(corridorRadius),\(polyline))[highway~"^(\(drivableHighways))$"];
        out tags geom;
        """
        var body = URLComponents()
        body.queryItems = [URLQueryItem(name: "data", value: query)]
        let bodyData = (body.percentEncodedQuery ?? "")
            .replacingOccurrences(of: "+", with: "%2B")
            .data(using: .utf8)

        for attempt in attempts {
            if attempt.delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(attempt.delay * 1_000_000_000))
            }
            if Task.isCancelled { return result }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 3 else {
                result.errors.append("sin tiempo (presupuesto agotado)")
                return result
            }
            let endpoint = endpoints[attempt.endpoint]
            var request = URLRequest(url: endpoint, timeoutInterval: min(requestTimeout + 3, remaining))
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = bodyData
            result.requests += 1
            let host = endpoint.host ?? "?"
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(status) else {
                    result.errors.append("\(host) HTTP \(status)")
                    continue
                }
                let decoded = try JSONDecoder().decode(OverpassResponse.self, from: data)
                if let remark = decoded.remark?.lowercased(), remark.contains("error") || remark.contains("timed out") {
                    result.errors.append("\(host) remark: \(remark.prefix(80))")
                    continue
                }
                result.ways = decoded.elements.compactMap(makeWay)
                return result
            } catch {
                result.errors.append("\(host) \(error.localizedDescription.prefix(80))")
            }
        }
        return result
    }

    static func makeWay(_ element: OverpassResponse.Element) -> OpenStreetMapWay? {
        guard let tags = element.tags,
              let geometry = element.geometry?.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }),
              geometry.count > 1 else { return nil }
        let highway = tags["highway"] ?? ""
        if let limit = speedLimitMetersPerSecond(from: tags) {
            return OpenStreetMapWay(geometry: geometry, speedLimitMetersPerSecond: limit, highway: highway, isInferred: false)
        }
        if let inferred = defaultSpeedLimit(forHighway: highway) {
            return OpenStreetMapWay(geometry: geometry, speedLimitMetersPerSecond: inferred, highway: highway, isInferred: true)
        }
        return nil
    }

    /// Un punto cada `spacing` metros (incluye el primero y el último).
    static func thin(_ coordinates: [CLLocationCoordinate2D], spacing: CLLocationDistance) -> [CLLocationCoordinate2D] {
        guard var last = coordinates.first else { return [] }
        var out = [last]
        var travelled: CLLocationDistance = 0
        for point in coordinates.dropFirst() {
            travelled += SpeedPlanner.distance(last, point)
            last = point
            if travelled >= spacing {
                out.append(point)
                travelled = 0
            }
        }
        if let final = coordinates.last, let tail = out.last,
           tail.latitude != final.latitude || tail.longitude != final.longitude {
            out.append(final)
        }
        return out
    }
}
