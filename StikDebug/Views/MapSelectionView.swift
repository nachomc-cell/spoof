//
//  MapSelectionView.swift
//  StikDebug
//
//  Created by Stephen on 11/3/25.
//

import SwiftUI
import MapKit
import UIKit
import UniformTypeIdentifiers

private struct CoordinateSnapshot: Equatable {
    let latitude: Double
    let longitude: Double

    init(_ coordinate: CLLocationCoordinate2D) {
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private struct RouteSearchSelection {
    let title: String
    let coordinate: CLLocationCoordinate2D
}

private enum RouteSearchField {
    case start
    case end
}

private struct RouteSimulationPlan {
    let displayCoordinates: [CLLocationCoordinate2D]
    let distance: CLLocationDistance
    let expectedTravelTime: TimeInterval
}

private enum RouteSimulationDefaults {
    static let pathSamplingDistance: CLLocationDistance = 10
    static let importedRouteFallbackSpeedMetersPerSecond: CLLocationSpeed = 13.4
}

private extension MKPolyline {
    var coordinateArray: [CLLocationCoordinate2D] {
        var coordinates = [CLLocationCoordinate2D](
            repeating: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            count: pointCount
        )
        getCoordinates(&coordinates, range: NSRange(location: 0, length: pointCount))
        return coordinates
    }
}

private func interpolateCoordinate(
    from start: CLLocationCoordinate2D,
    to end: CLLocationCoordinate2D,
    fraction: Double
) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(
        latitude: start.latitude + ((end.latitude - start.latitude) * fraction),
        longitude: start.longitude + ((end.longitude - start.longitude) * fraction)
    )
}

private func sampledRouteCoordinates(
    from coordinates: [CLLocationCoordinate2D],
    targetDistance: CLLocationDistance
) -> [CLLocationCoordinate2D] {
    guard coordinates.count > 1 else { return coordinates }

    var sampled = [coordinates[0]]
    for (start, end) in zip(coordinates, coordinates.dropFirst()) {
        let distance = CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
        let segmentCount = max(1, Int(ceil(distance / targetDistance)))
        for index in 1...segmentCount {
            let point = interpolateCoordinate(
                from: start,
                to: end,
                fraction: Double(index) / Double(segmentCount)
            )
            if sampled.last.map(CoordinateSnapshot.init) != CoordinateSnapshot(point) {
                sampled.append(point)
            }
        }
    }

    return sampled
}

private func distanceAlong(_ coordinates: [CLLocationCoordinate2D]) -> CLLocationDistance {
    zip(coordinates, coordinates.dropFirst()).reduce(0) { total, pair in
        total + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
            .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
    }
}

/// Plan inmediato sin límites de vía (velocidad alternativa: media de Apple).
/// Permite empezar la ruta sin esperar a OpenStreetMap.
private func quickMotionPlan(
    displayCoordinates: [CLLocationCoordinate2D],
    fallbackSpeedMetersPerSecond: CLLocationSpeed,
    profile: TransportProfile = .preset(.car)
) -> MotionPlan {
    MotionPlan(profile: SpeedPlanner.plan(
        coordinates: displayCoordinates,
        profile: profile,
        appleAverageSpeed: fallbackSpeedMetersPerSecond
    ))
}

/// Plan con los límites de velocidad de OpenStreetMap (consulta por pasillo,
/// con reintentos). Devuelve también el informe de la descarga.
private func osmMotionPlan(
    displayCoordinates: [CLLocationCoordinate2D],
    fallbackSpeedMetersPerSecond: CLLocationSpeed,
    profile: TransportProfile = .preset(.car)
) async -> (MotionPlan, SpeedLimitFetchReport) {
    let (speedWays, report) = await SpeedLimitFetcher.fetch(along: displayCoordinates)
    let speedProfile = SpeedPlanner.plan(
        coordinates: displayCoordinates,
        profile: profile,
        appleAverageSpeed: fallbackSpeedMetersPerSecond,
        speedLimit: speedWays.isEmpty ? nil : { start, end in
            nearestSpeedLimit(forSegmentFrom: start, to: end, using: speedWays)
        }
    )
    return (MotionPlan(profile: speedProfile), report)
}

/// Registra el plan: resumen del planificador, informe de OpenStreetMap y una
/// muestra cada 500 m [km, límite, crucero, curva, final (km/h), qué limita].
private func logRoutePlan(phase: String, plan: MotionPlan, report: SpeedLimitFetchReport?) {
    let p = plan.profile
    func kmh(_ v: Double) -> Double { v.isFinite ? (v * 36).rounded() / 10 : -1 }
    var samples: [[Any]] = []
    var next = 0.0
    for i in 0..<p.points.count where p.distances[i] >= next && samples.count < 120 {
        samples.append([
            (p.distances[i] / 100).rounded() / 10,
            p.receivedLimits[i].map(kmh) ?? -1,
            kmh(p.cruiseSpeeds[i]),
            kmh(p.curveSpeeds[i]),
            kmh(p.speeds[i]),
            p.limiter(at: i).rawValue
        ])
        next += 500
    }
    var fields = p.diagnosticSummary()
    fields["phase"] = phase
    fields["mode"] = p.profile.mode.rawValue
    fields["distance_m"] = Int(plan.distance)
    fields["duration_s"] = Int(plan.duration)
    fields["avg_kmh"] = kmh(plan.averageSpeed)
    fields["samples"] = samples
    if let report { fields.merge(report.logFields) { $1 } }
    DiagnosticLog.shared.log("route_plan", fields)
}

private enum CoordinateImportError: LocalizedError {
    case emptyFile
    case noCoordinates

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "El archivo seleccionado está vacío."
        case .noCoordinates:
            return "No se encontraron coordenadas válidas. Usa GPX, GeoJSON, JSON, CSV o texto con latitud y longitud."
        }
    }
}

private enum CoordinateImportParser {
    static let supportedContentTypes: [UTType] = [
        .plainText,
        .commaSeparatedText,
        .json,
        .xml,
        UTType(filenameExtension: "gpx", conformingTo: .xml) ?? .xml,
        UTType(filenameExtension: "kml", conformingTo: .xml) ?? .xml,
        UTType(filenameExtension: "geojson", conformingTo: .json) ?? .json
    ]

    private enum CoordinateOrder {
        case latitudeLongitude
        case longitudeLatitude
    }

    static func parse(url: URL) throws -> [CLLocationCoordinate2D] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw CoordinateImportError.emptyFile }

        let fileExtension = url.pathExtension.lowercased()
        if fileExtension == "json" || fileExtension == "geojson" {
            if let coordinates = try? parseJSONCoordinates(from: data),
               !coordinates.isEmpty {
                return coordinates
            }
        }

        if fileExtension == "gpx" || fileExtension == "kml" || fileExtension == "xml" {
            let coordinates = parseXMLCoordinates(from: data)
            if !coordinates.isEmpty {
                return coordinates
            }
        }

        if let text = decodedText(from: data) {
            let coordinates = parseInline(text)
            if !coordinates.isEmpty {
                return coordinates
            }
        }

        if let coordinates = try? parseJSONCoordinates(from: data),
           !coordinates.isEmpty {
            return coordinates
        }

        let coordinates = parseXMLCoordinates(from: data)
        if !coordinates.isEmpty {
            return coordinates
        }

        throw CoordinateImportError.noCoordinates
    }

    static func parseInline(_ text: String) -> [CLLocationCoordinate2D] {
        sanitized(parseTextCoordinates(from: text))
    }

    private static func decodedText(from data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .ascii)
    }

    private static func sanitized(_ coordinates: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        var result: [CLLocationCoordinate2D] = []
        for coordinate in coordinates where CLLocationCoordinate2DIsValid(coordinate) {
            if result.last.map(CoordinateSnapshot.init) == CoordinateSnapshot(coordinate) {
                continue
            }
            result.append(coordinate)
        }
        return result
    }

    private static func coordinate(
        first: Double,
        second: Double,
        order: CoordinateOrder
    ) -> CLLocationCoordinate2D? {
        let preferred: CLLocationCoordinate2D
        let fallback: CLLocationCoordinate2D

        switch order {
        case .latitudeLongitude:
            preferred = CLLocationCoordinate2D(latitude: first, longitude: second)
            fallback = CLLocationCoordinate2D(latitude: second, longitude: first)
        case .longitudeLatitude:
            preferred = CLLocationCoordinate2D(latitude: second, longitude: first)
            fallback = CLLocationCoordinate2D(latitude: first, longitude: second)
        }

        if CLLocationCoordinate2DIsValid(preferred) {
            return preferred
        }
        if CLLocationCoordinate2DIsValid(fallback) {
            return fallback
        }
        return nil
    }

    private static func parseJSONCoordinates(from data: Data) throws -> [CLLocationCoordinate2D] {
        let object = try JSONSerialization.jsonObject(with: data)
        return sanitized(coordinates(fromJSONObject: object, order: .latitudeLongitude))
    }

    private static func coordinates(
        fromJSONObject object: Any,
        order: CoordinateOrder
    ) -> [CLLocationCoordinate2D] {
        if let dictionary = object as? [String: Any] {
            if let latitude = numberValue(forAnyKey: ["latitude", "lat"], in: dictionary),
               let longitude = numberValue(forAnyKey: ["longitude", "lon", "lng"], in: dictionary),
               let coordinate = coordinate(first: latitude, second: longitude, order: .latitudeLongitude) {
                return [coordinate]
            }

            if let geometry = dictionary["geometry"] {
                return coordinates(fromJSONObject: geometry, order: order)
            }

            if let type = dictionary["type"] as? String {
                let loweredType = type.lowercased()
                if loweredType == "featurecollection",
                   let features = dictionary["features"] as? [Any] {
                    return features.flatMap { coordinates(fromJSONObject: $0, order: .longitudeLatitude) }
                }
                if loweredType == "geometrycollection",
                   let geometries = dictionary["geometries"] as? [Any] {
                    return geometries.flatMap { coordinates(fromJSONObject: $0, order: .longitudeLatitude) }
                }
                if let coordinateObject = dictionary["coordinates"] {
                    return coordinates(fromJSONObject: coordinateObject, order: .longitudeLatitude)
                }
            }

            return dictionary.values.flatMap { coordinates(fromJSONObject: $0, order: order) }
        }

        if let array = object as? [Any] {
            if array.count >= 2,
               let first = numericValue(array[0]),
               let second = numericValue(array[1]),
               let coordinate = coordinate(first: first, second: second, order: order) {
                return [coordinate]
            }

            return array.flatMap { coordinates(fromJSONObject: $0, order: order) }
        }

        return []
    }

    private static func numericValue(_ value: Any) -> Double? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func numberValue(forAnyKey keys: [String], in dictionary: [String: Any]) -> Double? {
        let keyedValues = Dictionary(uniqueKeysWithValues: dictionary.map { ($0.key.lowercased(), $0.value) })
        for key in keys {
            if let value = keyedValues[key],
               let number = numericValue(value) {
                return number
            }
        }
        return nil
    }

    private static func parseXMLCoordinates(from data: Data) -> [CLLocationCoordinate2D] {
        let collector = XMLCoordinateCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else { return [] }
        return sanitized(collector.coordinates)
    }

    private final class XMLCoordinateCollector: NSObject, XMLParserDelegate {
        var coordinates: [CLLocationCoordinate2D] = []
        private var isCollectingKMLCoordinates = false
        private var kmlCoordinateBuffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.lowercased()
            if ["wpt", "trkpt", "rtept"].contains(name),
               let latitude = Double(attributeDict["lat"] ?? ""),
               let longitude = Double(attributeDict["lon"] ?? ""),
               let coordinate = CoordinateImportParser.coordinate(
                    first: latitude,
                    second: longitude,
                    order: .latitudeLongitude
               ) {
                coordinates.append(coordinate)
            } else if name == "coordinates" {
                isCollectingKMLCoordinates = true
                kmlCoordinateBuffer = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if isCollectingKMLCoordinates {
                kmlCoordinateBuffer += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard elementName.lowercased() == "coordinates" else { return }
            coordinates.append(contentsOf: CoordinateImportParser.parseKMLCoordinateText(kmlCoordinateBuffer))
            isCollectingKMLCoordinates = false
            kmlCoordinateBuffer = ""
        }
    }

    private static func parseKMLCoordinateText(_ text: String) -> [CLLocationCoordinate2D] {
        text
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { token -> CLLocationCoordinate2D? in
                let values = token
                    .split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard values.count >= 2 else { return nil }
                return coordinate(first: values[0], second: values[1], order: .longitudeLatitude)
            }
    }

    private static func parseTextCoordinates(from text: String) -> [CLLocationCoordinate2D] {
        var coordinates: [CLLocationCoordinate2D] = []
        var headerIndices: (latitude: Int, longitude: Int)?

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fields = splitFields(trimmed)
            if headerIndices == nil,
               let detectedHeader = detectHeader(in: fields) {
                headerIndices = detectedHeader
                continue
            }

            if let headerIndices,
               fields.indices.contains(headerIndices.latitude),
               fields.indices.contains(headerIndices.longitude),
               let latitude = numbers(in: fields[headerIndices.latitude]).first,
               let longitude = numbers(in: fields[headerIndices.longitude]).first,
               let coordinate = coordinate(first: latitude, second: longitude, order: .latitudeLongitude) {
                coordinates.append(coordinate)
                continue
            }

            let values = numbers(in: trimmed)
            if values.count >= 2,
               let coordinate = coordinate(first: values[0], second: values[1], order: .latitudeLongitude) {
                coordinates.append(coordinate)
            }
        }

        return coordinates
    }

    private static func splitFields(_ line: String) -> [String] {
        line
            .split { character in
                character == "," ||
                character == ";" ||
                character == "\t"
            }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func detectHeader(in fields: [String]) -> (latitude: Int, longitude: Int)? {
        let lowered = fields.map { $0.lowercased() }
        guard let latitude = lowered.firstIndex(where: { $0 == "lat" || $0 == "latitude" }),
              let longitude = lowered.firstIndex(where: { $0 == "lon" || $0 == "lng" || $0 == "long" || $0 == "longitude" }) else {
            return nil
        }
        return (latitude, longitude)
    }

    private static func numbers(in text: String) -> [Double] {
        let pattern = #"[-+]?(?:\d+(?:\.\d*)?|\.\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return Double(text[matchRange])
        }
    }
}

// MARK: - Bookmark Model

struct LocationBookmark: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - Search Completer

@MainActor
final class LocationSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func update(query: String) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            results = []
            completer.queryFragment = ""
            return
        }
        completer.queryFragment = query
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        Task { @MainActor in self.results = results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.results = [] }
    }
}

struct LocationSimulationView: View {
    @ObservedObject private var tunnel = TunnelManager.shared
    @State private var showConnectedStatus = true
    @State private var locationConnectionNotice: String?
    @State private var connectionErrorMessage: String?
    private var isDeviceConnected: Bool {
        tunnel.isConnected && !tunnel.isStarting && tunnel.lastError == nil && connectionErrorMessage == nil
    }
    @ObservedObject private var simulationSession = LocationSimulationSession.shared
    @ObservedObject private var connectFlow = ConnectFlow.shared
    @ObservedObject private var health = SimulationHealth.shared
    @ObservedObject private var scheduled = ScheduledDeparture.shared
    @ObservedObject private var routeFavorites = RouteFavoritesStore.shared
    @ObservedObject private var tripHistory = TripHistoryStore.shared
    @State private var showHistory = false
    @State private var pinPlaceName: String?
    @State private var showScheduleSheet = false
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)

    @State private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @State private var routeLoadTask: Task<Void, Never>?
    @State private var routeSpeedPrefetchTask: Task<Void, Never>?
    @State private var isBusy = false
    @State private var isLoadingRoute = false
    @State private var isPrefetchingRouteSpeeds = false
    @State private var isImportingCoordinates = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    @State private var searchText = ""
    @StateObject private var searchCompleter = LocationSearchCompleter()
    @State private var showCoordinateImporter = false
    @State private var showRouteSearch = false
    @State private var routeStartSelection: RouteSearchSelection?
    @State private var routeEndSelection: RouteSearchSelection?
    @State private var routePlan: RouteSimulationPlan?
    @State private var routePolyline: MKPolyline?
    @State private var routeMotionPlan: MotionPlan?
    @State private var speedLimitStatus: String?
    @State private var routeSteps: [RouteStepInfo] = []
    @State private var importedRouteCoordinates: [CLLocationCoordinate2D]?
    @State private var routeFallbackSpeed: CLLocationSpeed = 13.4
    @State private var followRoute = true
    @AppStorage("route.mode") private var routeModeRaw = TransportMode.car.rawValue
    @AppStorage("route.customKmh") private var routeCustomKmh = 50.0
    @AppStorage("route.customBase") private var routeCustomBaseRaw = TransportMode.car.rawValue
    @AppStorage("route.busStops") private var routeBusStops = false
    @ObservedObject private var routePlayer = RoutePlayer.shared
    @State private var routePlaybackCoordinate: CLLocationCoordinate2D?
    @State private var simulatedCoordinate: CLLocationCoordinate2D?
    @State private var routeRequestID = UUID()

    private static let routeDurationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()

    // Bookmarks
    @State private var bookmarks: [LocationBookmark] = []
    @State private var showBookmarks = false
    @State private var showSaveBookmark = false
    @State private var newBookmarkName = ""

    private var pairingFilePath: String {
        PairingFileStore.prepareURL().path
    }

    private var pairingExists: Bool {
        FileManager.default.fileExists(atPath: pairingFilePath)
    }

    private var deviceIP: String {
        DeviceConnectionContext.targetIPAddress
    }

    private var routeStartCoordinate: CLLocationCoordinate2D? {
        routeStartSelection?.coordinate
    }

    private var routeEndCoordinate: CLLocationCoordinate2D? {
        routeEndSelection?.coordinate
    }

    private var hasActiveSimulation: Bool {
        simulationSession.isActive || simulatedCoordinate != nil || routePlayer.isActive
    }

    private var isRouteRunning: Bool {
        routePlayer.isActive || simulationSession.routeCoordinates != nil
    }

    private var hasRouteContext: Bool {
        routeStartSelection != nil ||
        routeEndSelection != nil ||
        routePlan != nil ||
        isLoadingRoute ||
        isPrefetchingRouteSpeeds ||
        routePlaybackCoordinate != nil ||
        simulationSession.routeCoordinates != nil
    }

    private var displayedRouteCoordinate: CLLocationCoordinate2D? {
        simulationSession.routeCoordinates == nil ? routePlaybackCoordinate : simulationSession.coordinate
    }

    private var routeSummaryText: String? {
        guard let routePlan else { return nil }
        let distanceText = Measurement(
            value: routePlan.distance / 1000,
            unit: UnitLength.kilometers
        ).formatted(.measurement(width: .abbreviated, usage: .road))
        let duration = routeMotionPlan?.duration ?? routePlan.expectedTravelTime
        let durationText = Self.routeDurationFormatter.string(from: duration)
        if let durationText, !durationText.isEmpty {
            return "\(distanceText) • llegada en \(durationText)"
        }
        return distanceText
    }

    private var routeMode: Binding<TransportMode> {
        Binding(get: { TransportMode(rawValue: routeModeRaw) ?? .car },
                set: { routeModeRaw = $0.rawValue })
    }

    private var routeCustomBase: Binding<TransportMode> {
        Binding(get: { TransportMode(rawValue: routeCustomBaseRaw) ?? .car },
                set: { routeCustomBaseRaw = $0.rawValue })
    }

    /// Perfil elegido en la hoja "Cómo llegar".
    private var currentRouteProfile: TransportProfile {
        let mode = TransportMode(rawValue: routeModeRaw) ?? .car
        switch mode {
        case .custom:
            return .custom(speedKmh: routeCustomKmh, base: TransportMode(rawValue: routeCustomBaseRaw) ?? .car)
        case .bus:
            return TransportProfile.preset(.bus).withBusStops(routeBusStops)
        default:
            return .preset(mode)
        }
    }

    /// Simulando un punto fijo (no una ruta).
    private var isSimulatingPoint: Bool {
        simulationSession.isActive && simulationSession.routeCoordinates == nil && !routePlayer.isActive && !isWaitingDeparture
    }

    /// Esperando una salida programada: la app queda bloqueada en ese modo.
    private var isWaitingDeparture: Bool {
        scheduled.status == .waiting && !routePlayer.isActive
    }

    private var routeStatusText: String {
        if simulationSession.routeCoordinates != nil {
            guard let state = routePlayer.state, routePlayer.isActive else {
                return "Simulación de ruta activa."
            }
            let speed = Int((state.speed * 3.6).rounded())
            let remaining = Measurement(value: routePlayer.remainingDistance / 1000, unit: UnitLength.kilometers)
                .formatted(.measurement(width: .abbreviated, usage: .road))
            let stop = state.isDwelling ? " · en parada" : ""
            return "En ruta · \(speed) km/h · quedan \(remaining)\(stop)"
        }
        if isLoadingRoute {
            return "Calculando ruta…"
        }
        if isPrefetchingRouteSpeeds {
            return "Obteniendo velocidades de la vía…"
        }
        if routePlan != nil {
            return "Ruta lista."
        }
        if routeStartSelection != nil || routeEndSelection != nil {
            return "Elige el origen y el destino para crear la ruta."
        }
        return "Planifica una ruta desde la barra de herramientas."
    }

    private var routeAttributionLink: some View {
        Link(
            "Límites de velocidad © colaboradores de OpenStreetMap (ODbL)",
            destination: OpenStreetMapSpeedLimitService.copyrightURL
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var searchResultsListBase: some View {
        List(searchCompleter.results.prefix(5), id: \.self) { result in
            Button {
                selectSearchResult(result)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title)
                        .font(.subheadline)
                    if !result.subtitle.isEmpty {
                        Text(result.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .frame(maxHeight: 350)
        .scrollDisabled(true)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        if #available(iOS 26, *) {
            searchResultsListBase
                .glassEffect(in: .rect(cornerRadius: 12))
        } else {
            searchResultsListBase
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            MapReader { proxy in
                Map(position: $position) {
                    if hasRouteContext {
                        if let routePolyline {
                            MapPolyline(routePolyline)
                                .stroke(.blue.opacity(0.8), lineWidth: 5)
                        }
                        if let routeStartCoordinate {
                            Marker("Inicio", coordinate: routeStartCoordinate)
                                .tint(.green)
                        }
                        if let routeEndCoordinate {
                            Marker("Destino", coordinate: routeEndCoordinate)
                                .tint(.red)
                        }
                        if let displayedRouteCoordinate {
                            Annotation("", coordinate: displayedRouteCoordinate) {
                                Circle()
                                    .fill(.blue)
                                    .frame(width: 22, height: 22)
                                    .overlay(Circle().stroke(.white, lineWidth: 4))
                                    .shadow(radius: 3)
                            }
                        }
                    } else if let coordinate {
                        Marker("Punto", coordinate: coordinate)
                            .tint(.red)
                    }
                    // Tu ubicación (real, o la simulada si hay simulación).
                    // Sin esto el punto azul desaparecía al mover el mapa.
                    if !routePlayer.isActive {
                        UserAnnotation()
                    }
                }
                .mapStyle(.standard(elevation: .realistic))
                .onTapGesture { point in
                    // Con una ruta en pantalla (vista previa, espera o en marcha)
                    // tocar el mapa no pone un punto ni cierra la ruta: se
                    // cierra con la X de «Cómo llegar».
                    guard !hasRouteContext else { return }
                    if let loc = proxy.convert(point, from: .local) {
                        applySelection(loc)
                    }
                }
                .mapControls {
                    MapCompass()
                }
            }
                .ignoresSafeArea()
                .onChange(of: coordinate.map(CoordinateSnapshot.init)) { _, new in
                    if let new {
                        position = .region(
                            MKCoordinateRegion(
                                center: new.coordinate,
                                latitudinalMeters: 1000,
                                longitudinalMeters: 1000
                            )
                        )
                    }
                }

            VStack(spacing: 0) {
                if !routePlayer.isActive && !searchCompleter.results.isEmpty {
                    searchResultsList
                }

                Spacer()

                VStack(spacing: 12) {
                    if !routePlayer.isActive && !isWaitingDeparture {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation {
                                    position = .userLocation(fallback: .automatic)
                                }
                            } label: {
                                Image(systemName: "location.fill")
                                    .font(.title3)
                                    .frame(width: 40, height: 40)
                            }
                            .buttonBorderShape(.circle)
                            .spoofGlassButton()
                            .accessibilityLabel("Ir a mi ubicación")
                        }
                    }

                    if isImportingCoordinates {
                        ProgressView("Importando coordenadas…")
                            .font(.footnote)
                    }

                    if hasRouteContext {
                        routeControls
                    } else {
                        pinControls
                    }
                }
                .padding(.bottom, 12)
                .padding(.horizontal, 12)
            }
        }
        .safeAreaInset(edge: .top) {
            if connectFlow.isActive || health.state != .healthy || scheduled.status == .interrupted || locationConnectionNotice != nil || !isDeviceConnected || showConnectedStatus || tunnel.connectionNotice != nil {
                Group {
                    if connectFlow.isActive {
                        ConnectFlowBanner(flow: connectFlow)
                    } else if health.state != .healthy {
                        SimulationHealthBanner(health: health, flow: connectFlow)
                    } else if scheduled.status == .interrupted {
                        ScheduledDepartureBanner(
                            scheduled: scheduled,
                            onCancel: { ScheduledDeparture.shared.cancel() },
                            onResume: {
                                restoreScheduledRouteIfNeeded()
                                ScheduledDeparture.shared.resume()
                                parkAtScheduledOrigin()
                            },
                            onDepartNow: {
                                restoreScheduledRouteIfNeeded()
                                startScheduledRoute()
                            }
                        )
                    } else if connectFlow.isCellularOnly && !simulationSession.isActive && !tunnel.isConnected {
                        Label("Con datos móviles: elige un punto y toca «Simular ubicación». Spoof te pedirá el modo avión solo unos segundos.", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let notice = locationConnectionNotice {
                        Label(notice, systemImage: "airplane")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        DeviceConnectionStatusView(errorMessage: connectionErrorMessage)
                    }
                }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
            }
        }
        .task(id: isDeviceConnected) {
            showConnectedStatus = true
            guard isDeviceConnected else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                showConnectedStatus = false
            } catch {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .locationTunnelConnected).receive(on: DispatchQueue.main)) { notification in
            locationConnectionNotice = notification.object as? String
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopSimulationRequested).receive(on: DispatchQueue.main)) { _ in
            // Botón Detener del widget (StopSimulationIntent).
            DiagnosticLog.shared.log("widget", ["step": "stop_intent"])
            guard simulationSession.isActive || routePlayer.isActive else { return }
            clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: .togglePauseRequested).receive(on: DispatchQueue.main)) { _ in
            // Botón Pausar/Reanudar del widget (PauseSimulationIntent).
            DiagnosticLog.shared.log("widget", ["step": "pause_intent"])
            guard routePlayer.isActive else { return }
            routePlayer.isPaused ? routePlayer.resume() : routePlayer.pause()
        }
        .onReceive(AppActionCenter.shared.$pending.compactMap { $0 }.receive(on: DispatchQueue.main)) { _ in
            handleAppAction()
        }
        .onReceive(NotificationCenter.default.publisher(for: .connectFlowReady).receive(on: DispatchQueue.main)) { _ in
            runPendingFlowSimulation()
        }
        .onReceive(routePlayer.$state.receive(on: DispatchQueue.main)) { state in
            guard routePlayer.isActive, let state else { return }
            routePlaybackCoordinate = state.coordinate
            if followRoute {
                let distance: CLLocationDistance = state.speed > 20 ? 1500 : (state.speed > 7 ? 900 : 450)
                withAnimation(.linear(duration: 1)) {
                    position = .camera(MapCamera(centerCoordinate: state.coordinate,
                                                 distance: distance,
                                                 heading: state.course,
                                                 pitch: 45))
                }
            }
        }
        .onChange(of: routeModeRaw) { _, _ in routeSettingsChanged(routeChanges: true) }
        .onChange(of: routeCustomBaseRaw) { _, _ in routeSettingsChanged(routeChanges: true) }
        .onChange(of: routeCustomKmh) { _, _ in routeSettingsChanged(routeChanges: false) }
        .onChange(of: routeBusStops) { _, _ in routeSettingsChanged(routeChanges: false) }
        .task(id: locationConnectionNotice) {
            guard locationConnectionNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            locationConnectionNotice = nil
        }
        .navigationBarTitleDisplayMode(.inline)
        // Durante la ruta se ocultan el buscador y los botones superiores.
        // Durante una ruta, la espera de una salida o la simulación de un punto
        // fijo se ocultan el buscador y los botones hasta que se detenga.
        .toolbar(routePlayer.isActive || isWaitingDeparture || isSimulatingPoint ? .hidden : .visible, for: .navigationBar)
        .toolbar(isWaitingDeparture ? .hidden : .visible, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button {
                    showBookmarks = true
                } label: {
                    Image(systemName: "bookmark.fill")
                }

                Button {
                    showHistory = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .disabled(isRouteRunning)
                .accessibilityLabel("Historial")

                Button {
                    showRouteSearch = true
                } label: {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                }
                .disabled(isBusy || isRouteRunning)

            }
            ToolbarItem(placement: .topBarTrailing) {
                TextField("Buscar lugar…", text: $searchText)
                    .padding(.leading, 6)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onChange(of: searchText) { _, newValue in
                        searchCompleter.update(query: newValue)
                    }
                    .onSubmit {
                        applyCoordinatesFromSearchText()
                    }
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .alert("Guardar favorito", isPresented: $showSaveBookmark) {
            TextField("Nombre", text: $newBookmarkName)
            Button("Guardar") { addBookmark() }
            Button("Cancelar", role: .cancel) { newBookmarkName = "" }
        } message: {
            Text("Escribe un nombre para este lugar.")
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarksView(bookmarks: $bookmarks, routes: routeFavorites) { bookmark in
                applySelection(bookmark.coordinate)
                showBookmarks = false
            } onDelete: { offsets in
                bookmarks.remove(atOffsets: offsets)
                saveBookmarks()
            } onSelectRoute: { favorite in
                loadRouteFavorite(favorite)
                showBookmarks = false
            }
        }
        .sheet(isPresented: $showHistory) {
            TripHistoryView(store: tripHistory) { entry in
                showHistory = false
                repeatHistoryEntry(entry)
            } onFavorite: { entry in
                favoriteHistoryEntry(entry)
            }
        }
        .sheet(isPresented: $showScheduleSheet) {
            ScheduleDepartureSheet(destinationTitle: routeEndSelection?.title) { date in
                scheduleDeparture(at: date)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .scheduledDepartureFired)) { _ in
            startScheduledRoute()
        }
        .sheet(isPresented: $showRouteSearch) {
            RouteSearchSheet(
                initialStart: routeStartSelection,
                initialEnd: routeEndSelection
            ) { startSelection, endSelection in
                routeStartSelection = startSelection
                routeEndSelection = endSelection
                refreshRoute()
            }
        }
        .fileImporter(
            isPresented: $showCoordinateImporter,
            allowedContentTypes: CoordinateImportParser.supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            importCoordinates(result)
        }
        .onAppear {
            loadBookmarks()
            // Sin la pestaña JIT, el túnel general (y el montaje de la DDI)
            // se arranca aquí. Con una simulación activa no se toca: la
            // simulación usa su propio túnel.
            Task { await autoConnectIfPossible() }
            if scheduled.status == .interrupted { restoreScheduledRouteIfNeeded() }
            if let routeCoordinates = simulationSession.routeCoordinates {
                coordinate = nil
                routePolyline = makeRoutePolyline(for: routeCoordinates)
                routeStartSelection = routeCoordinates.first.map {
                    RouteSearchSelection(title: "Inicio de la ruta", coordinate: $0)
                }
                routeEndSelection = routeCoordinates.last.map {
                    RouteSearchSelection(title: "Fin de la ruta", coordinate: $0)
                }
                if let routePolyline {
                    position = .rect(routePolyline.boundingMapRect)
                }
            } else if let activeCoordinate = simulationSession.coordinate {
                coordinate = activeCoordinate
                simulatedCoordinate = activeCoordinate
            }
        }
        .onDisappear {
            locationConnectionNotice = nil
            routeLoadTask?.cancel()
            routeLoadTask = nil
            routeSpeedPrefetchTask?.cancel()
            routeSpeedPrefetchTask = nil
            endBackgroundTask()
        }
    }

    // MARK: - Rutas favoritas

    private var currentRouteFavorite: RouteFavorite? {
        guard let start = routeStartSelection?.coordinate, let end = routeEndSelection?.coordinate else { return nil }
        return routeFavorites.favorite(start: start, end: end, mode: routeModeRaw)
    }

    private func toggleRouteFavorite() {
        if let existing = currentRouteFavorite {
            routeFavorites.remove(id: existing.id)
            return
        }
        guard let start = routeStartSelection, let end = routeEndSelection else { return }
        let isCustom = routeModeRaw == TransportMode.custom.rawValue
        routeFavorites.add(RouteFavorite(
            name: "\(start.title) → \(end.title)",
            start: ScheduledEndpoint(title: start.title, latitude: start.coordinate.latitude, longitude: start.coordinate.longitude),
            end: ScheduledEndpoint(title: end.title, latitude: end.coordinate.latitude, longitude: end.coordinate.longitude),
            mode: routeModeRaw,
            customKmh: isCustom ? routeCustomKmh : nil,
            customBase: isCustom ? routeCustomBaseRaw : nil
        ))
    }

    private func loadRouteFavorite(_ favorite: RouteFavorite) {
        guard !isRouteRunning, !isWaitingDeparture else { return }
        if let kmh = favorite.customKmh { routeCustomKmh = kmh }
        if let base = favorite.customBase { routeCustomBaseRaw = base }
        routeModeRaw = favorite.mode
        routeStartSelection = RouteSearchSelection(title: favorite.start.title, coordinate: favorite.start.coordinate)
        routeEndSelection = RouteSearchSelection(title: favorite.end.title, coordinate: favorite.end.coordinate)
        refreshRoute()
    }

    // MARK: - Historial

    private func repeatHistoryEntry(_ entry: TripHistoryEntry) {
        guard !isRouteRunning, !isWaitingDeparture else { return }
        switch entry.kind {
        case .point:
            if hasRouteContext { resetRouteSelection() }
            applySelection(entry.start.coordinate)
        case .route:
            guard let end = entry.end else { return }
            loadRouteFavorite(RouteFavorite(
                name: entry.title, start: entry.start, end: end,
                mode: entry.mode ?? TransportMode.car.rawValue,
                customKmh: entry.customKmh, customBase: entry.customBase
            ))
        }
    }

    private func favoriteHistoryEntry(_ entry: TripHistoryEntry) {
        switch entry.kind {
        case .point:
            bookmarks.append(LocationBookmark(name: entry.title, latitude: entry.start.latitude, longitude: entry.start.longitude))
            saveBookmarks()
        case .route:
            guard let end = entry.end else { return }
            let mode = entry.mode ?? TransportMode.car.rawValue
            if routeFavorites.favorite(start: entry.start.coordinate, end: end.coordinate, mode: mode) == nil {
                routeFavorites.add(RouteFavorite(
                    name: entry.title, start: entry.start, end: end, mode: mode,
                    customKmh: entry.customKmh, customBase: entry.customBase
                ))
            }
        }
    }

    // MARK: - Bookmarks

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: "locationBookmarks"),
              let decoded = try? JSONDecoder().decode([LocationBookmark].self, from: data) else { return }
        bookmarks = decoded
    }

    private func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "locationBookmarks")
        }
    }

    private func addBookmark() {
        guard let coord = coordinate else { return }
        let name = newBookmarkName.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = LocationBookmark(
            name: name.isEmpty ? String(format: "%.4f, %.4f", coord.latitude, coord.longitude) : name,
            latitude: coord.latitude,
            longitude: coord.longitude
        )
        bookmarks.append(bookmark)
        saveBookmarks()
        newBookmarkName = ""
    }

    private func setRoutePlan(_ plan: RouteSimulationPlan?) {
        routePlan = plan
        routePolyline = plan.flatMap { makeRoutePolyline(for: $0.displayCoordinates) }
    }

    private func makeRoutePolyline(for coordinates: [CLLocationCoordinate2D]) -> MKPolyline? {
        guard coordinates.count > 1 else { return nil }
        return coordinates.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return MKPolyline(coordinates: baseAddress, count: buffer.count)
        }
    }

    // MARK: - Location

    private func selectSearchResult(_ result: MKLocalSearchCompletion) {
        searchText = ""
        searchCompleter.results = []

        let request = MKLocalSearch.Request(completion: result)
        MKLocalSearch(request: request).start { response, _ in
            if let item = response?.mapItems.first {
                applySelection(item.placemark.coordinate)
            }
        }
    }

    private func applyCoordinatesFromSearchText() {
        let importedCoordinates = CoordinateImportParser.parseInline(searchText)
        guard !importedCoordinates.isEmpty else { return }

        searchText = ""
        searchCompleter.results = []
        applyImportedCoordinates(importedCoordinates, sourceName: "Importado")
    }

    private func importCoordinates(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let sourceName = url.deletingPathExtension().lastPathComponent
            isImportingCoordinates = true

            Task {
                do {
                    let coordinates = try await Task.detached(priority: .userInitiated) {
                        try CoordinateImportParser.parse(url: url)
                    }.value

                    await MainActor.run {
                        isImportingCoordinates = false
                        applyImportedCoordinates(
                            coordinates,
                            sourceName: sourceName.isEmpty ? "Importado" : sourceName
                        )
                    }
                } catch {
                    await MainActor.run {
                        isImportingCoordinates = false
                        showImportError(error)
                    }
                }
            }
        case .failure(let error):
            showImportError(error)
        }
    }

    private func applyImportedCoordinates(
        _ importedCoordinates: [CLLocationCoordinate2D],
        sourceName: String
    ) {
        guard !isRouteRunning else { return }

        let coordinates = importedCoordinates.filter(CLLocationCoordinate2DIsValid)
        guard let firstCoordinate = coordinates.first else {
            showImportError(CoordinateImportError.noCoordinates)
            return
        }

        if coordinates.count == 1 {
            applySelection(firstCoordinate)
            return
        }

        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        routeRequestID = UUID()
        setRoutePlan(nil)
        routeMotionPlan = nil
        speedLimitStatus = nil
        routePlaybackCoordinate = nil
        isLoadingRoute = false
        isPrefetchingRouteSpeeds = false
        coordinate = nil

        let displayCoordinates = sampledRouteCoordinates(
            from: coordinates,
            targetDistance: RouteSimulationDefaults.pathSamplingDistance
        )

        guard displayCoordinates.count > 1,
              let lastCoordinate = displayCoordinates.last else {
            applySelection(firstCoordinate)
            return
        }

        let distance = distanceAlong(displayCoordinates)
        let fallbackSpeed = RouteSimulationDefaults.importedRouteFallbackSpeedMetersPerSecond
        importedRouteCoordinates = displayCoordinates
        routeSteps = []
        routeStartSelection = RouteSearchSelection(title: "Inicio: \(sourceName)", coordinate: firstCoordinate)
        routeEndSelection = RouteSearchSelection(title: "Fin: \(sourceName)", coordinate: lastCoordinate)
        setRoutePlan(RouteSimulationPlan(
            displayCoordinates: displayCoordinates,
            distance: distance,
            expectedTravelTime: distance / fallbackSpeed
        ))

        if let routePolyline {
            position = .rect(routePolyline.boundingMapRect)
        }

        let requestID = UUID()
        routeRequestID = requestID
        planRouteSpeeds(displayCoordinates: displayCoordinates, fallbackSpeed: fallbackSpeed, requestID: requestID)
    }

    private func showImportError(_ error: Error) {
        alertTitle = "Error al importar"
        alertMessage = error.localizedDescription
        showAlert = true
    }

    @ViewBuilder
    private var pinControls: some View {
        if let coord = coordinate {
            PlaceCard(
                title: pinPlaceName ?? "Punto en el mapa",
                coordinate: coord,
                isFavorite: currentPlaceFavorite != nil,
                canSimulate: pairingExists && !isBusy && !isLoadingRoute,
                canStop: pairingExists && !isBusy && hasActiveSimulation,
                onToggleFavorite: togglePlaceFavorite,
                onStop: clear,
                onSimulate: simulate,
                onClose: { coordinate = nil },
                showsClose: !hasActiveSimulation
            )
            .task(id: CoordinateSnapshot(coord)) {
                pinPlaceName = nil
                pinPlaceName = await Self.placeName(for: coord)
            }
        } else {
            Text("Toca el mapa para poner un punto")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .spoofGlass(in: Capsule())
        }
    }

    // MARK: - Lugares favoritos

    private var currentPlaceFavorite: LocationBookmark? {
        guard let coord = coordinate else { return nil }
        let here = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        return bookmarks.first {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: here) < 30
        }
    }

    private func togglePlaceFavorite() {
        if let existing = currentPlaceFavorite {
            bookmarks.removeAll { $0.id == existing.id }
            saveBookmarks()
            return
        }
        guard let coord = coordinate else { return }
        bookmarks.insert(LocationBookmark(
            name: pinPlaceName ?? String(format: "%.5f, %.5f", coord.latitude, coord.longitude),
            latitude: coord.latitude,
            longitude: coord.longitude
        ), at: 0)
        saveBookmarks()
    }

    /// Nombre del sitio por geocodificación inversa (calle/lugar y ciudad).
    private static func placeName(for coordinate: CLLocationCoordinate2D) async -> String? {
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(
            CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        )
        guard let placemark = placemarks?.first else { return nil }
        var parts: [String] = []
        for part in [placemark.name, placemark.locality].compactMap({ $0 }) where !parts.contains(part) {
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var routeControls: some View {
        if isWaitingDeparture {
            ScheduledWaitingCard(
                scheduled: scheduled,
                plan: routeMotionPlan,
                modeTitle: currentRouteProfile.mode.title,
                onDepartNow: startScheduledRoute,
                onCancel: { ScheduledDeparture.shared.cancel() }
            )
        } else if routePlayer.isActive {
            RouteNavigationCard(
                player: routePlayer,
                modeTitle: currentRouteProfile.mode.title,
                follow: $followRoute,
                onStop: clear
            )
        } else {
            RoutePlannerCard(
                mode: routeMode,
                customKmh: $routeCustomKmh,
                customBase: routeCustomBase,
                busStops: $routeBusStops,
                startTitle: routeStartSelection?.title,
                endTitle: routeEndSelection?.title,
                plan: routeMotionPlan,
                isLoading: isLoadingRoute,
                speedLimitStatus: speedLimitStatus,
                canStart: pairingExists && !isBusy && !isLoadingRoute && routePlan != nil && routeMotionPlan != nil,
                onEdit: { if !isRouteRunning { showRouteSearch = true } },
                onClose: { if !isRouteRunning { resetRouteSelection() } else { clear() } },
                onGo: {
                    if scheduled.trip != nil { ScheduledDeparture.shared.departed() }
                    simulateRoute()
                },
                onSchedule: { showScheduleSheet = true },
                isFavorite: currentRouteFavorite != nil,
                onToggleFavorite: toggleRouteFavorite
            )
        }
    }

    private func simulate() {
        guard pairingExists, let coord = coordinate, !isBusy else { return }
        // Elegir y luego conectar: con solo datos móviles el túnel no se puede
        // abrir, así que se guarda el punto y se hace el truco del modo avión.
        // Con una simulación ya activa no hace falta: la sesión abierta
        // acepta coordenadas nuevas también con datos móviles.
        if !simulationSession.isActive, ConnectFlow.shared.shouldUseAirplaneFlow() {
            ConnectFlow.shared.begin(coordinate: coord)
            return
        }
        performSimulate(coord)
    }

    private func performSimulate(_ coord: CLLocationCoordinate2D, fromFlow: Bool = false) {
        runLocationCommand(
            errorTitle: "Error en la simulación",
            errorMessage: { code in
                "No se pudo simular la ubicación (error \(code)). Comprueba que el dispositivo está conectado y la DDI montada."
            },
            operation: { locationUpdateCode(for: coord) },
            onFailure: { code in
                if fromFlow { ConnectFlow.shared.connectFailed(code: code) }
            }
        ) {
            routePlaybackCoordinate = nil
            beginBackgroundTask()
            LocationSimulationSession.shared.clearRoute()
            startResendLoop(with: coord)
            if fromFlow { ConnectFlow.shared.connectSucceeded() }
            if !hasRouteContext { TripHistoryStore.shared.pointSimulated(coord, title: nil) }
        }
    }

    /// Al abrir Ubicación se intenta el túnel general solo si puede funcionar
    /// (WiFi o sin red). Con solo datos móviles fallaría siempre, así que no se
    /// intenta: el túnel se abre en el flujo del modo avión al tocar Simular.
    /// Nunca muestra alerta; el estado se ve en el aviso superior.
    @MainActor
    private func autoConnectIfPossible() async {
        var waited = 0.0
        while !connectFlow.networkKnown && waited < 2 {
            try? await Task.sleep(for: .milliseconds(100)); waited += 0.1
        }
        guard !simulationSession.isActive, !connectFlow.isActive,
              !tunnel.isConnected, !tunnel.isStarting,
              !connectFlow.isCellularOnly else { return }
        startTunnelInBackground(showErrorUI: false)
    }

    /// El flujo ya está sin datos móviles: se asegura el túnel general (que
    /// monta la DDI si hace falta, p. ej. tras reiniciar) y se envía el punto.
    private func runPendingFlowSimulation() {
        guard let coord = ConnectFlow.shared.pendingCoordinate else { return }
        let isRoute = ConnectFlow.shared.pendingIsRoute
        Task { @MainActor in
            if !tunnel.isConnected && !tunnel.isStarting {
                startTunnelInBackground(showErrorUI: false)
            }
            var waited = 0.0
            while waited < 15, !tunnel.isConnected {
                try? await Task.sleep(for: .milliseconds(500)); waited += 0.5
            }
            var ddiWait = 0.0
            while tunnel.isConnected, ddiWait < 6, !MountingProgress.shared.coolisMounted {
                try? await Task.sleep(for: .milliseconds(500)); ddiWait += 0.5
            }
            DiagnosticLog.shared.log("flow", [
                "step": "pre_simulate",
                "tunnel": tunnel.isConnected,
                "ddi": MountingProgress.shared.coolisMounted,
                "waited_s": waited + ddiWait
            ])
            if isRoute {
                performRouteSimulation(fromFlow: true)
            } else {
                performSimulate(coord, fromFlow: true)
            }
        }
    }

    private func simulateRoute() {
        guard pairingExists,
              routePlan != nil,
              let firstCoordinate = routeMotionPlan?.profile.points.first,
              !isBusy else {
            return
        }
        // Igual que el punto fijo: con solo datos móviles el túnel no se puede
        // abrir, así que primero el modo avión (Atajo o a mano) y luego la ruta.
        if !simulationSession.isActive, ConnectFlow.shared.shouldUseAirplaneFlow() {
            ConnectFlow.shared.begin(coordinate: firstCoordinate, forRoute: true)
            return
        }
        performRouteSimulation()
    }

    private func performRouteSimulation(fromFlow: Bool = false) {
        guard let routePlan,
              let motionPlan = routeMotionPlan,
              let firstCoordinate = motionPlan.profile.points.first else {
            if fromFlow { ConnectFlow.shared.connectFailed(code: -1) }
            return
        }
        stopResendLoop()
        cancelRoutePlayback(resetMarker: false)
        runLocationCommand(
            errorTitle: "Error en la simulación de ruta",
            errorMessage: { code in
                "No se pudo iniciar la simulación de ruta (error \(code)). Comprueba que el dispositivo está conectado y la DDI montada."
            },
            operation: { locationUpdateCode(for: firstCoordinate) },
            interceptFailure: { code in
                if fromFlow {
                    ConnectFlow.shared.connectFailed(code: code)
                    return false
                }
                // Error 3: túnel sin conectar. En vez del error genérico, lo
                // mismo que el punto fijo: Atajo de modo avión o aviso claro.
                guard code == 3 else { return false }
                DiagnosticLog.shared.log("flow", ["step": "route_tunnel_down", "shortcuts": ConnectFlow.shared.useShortcuts])
                if ConnectFlow.shared.useShortcuts || ConnectFlow.shared.isCellularOnly {
                    ConnectFlow.shared.begin(coordinate: firstCoordinate, forRoute: true)
                } else {
                    alertTitle = "Modo avión necesario"
                    alertMessage = "Activa el modo avión para iniciar la simulación de ruta."
                    showAlert = true
                }
                return true
            }
        ) {
            beginBackgroundTask()
            let routeID = LocationSimulationSession.shared.startRoute(
                at: firstCoordinate,
                coordinates: routePlan.displayCoordinates
            )
            simulatedCoordinate = nil
            routePlaybackCoordinate = firstCoordinate
            startRoutePlayback(routeID: routeID, plan: motionPlan)
            if fromFlow { ConnectFlow.shared.connectSucceeded() }
        }
    }

    private func runLocationCommand(
        errorTitle: String,
        errorMessage: @escaping (Int32) -> String,
        operation: @escaping () -> Int32,
        onFailure: ((Int32) -> Void)? = nil,
        interceptFailure: ((Int32) -> Bool)? = nil,
        onSuccess: @escaping () -> Void
    ) {
        isBusy = true
        LocationSimulationCommandQueue.shared.async {
            let code = operation()
            DispatchQueue.main.async {
                isBusy = false
                if code == 0 {
                    connectionErrorMessage = nil
                    onSuccess()
                } else if interceptFailure?(code) == true {
                    // Ya gestionado (p. ej. modo avión): sin alerta genérica.
                    locationConnectionNotice = nil
                } else {
                    alertTitle = errorTitle
                    alertMessage = errorMessage(code)
                    connectionErrorMessage = "Código \(code): \(alertMessage)"
                    locationConnectionNotice = nil
                    showAlert = true
                    onFailure?(code)
                }
            }
        }
    }

    private func clear() {
        guard pairingExists, !isBusy else { return }
        // Sin simulación no se puede esperar en el origen.
        ScheduledDeparture.shared.cancel()
        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        cancelRoutePlayback(resetMarker: true)
        stopResendLoop()
        LocationSimulationSession.shared.clearRoute()
        runLocationCommand(
            errorTitle: "Error al restaurar",
            errorMessage: { code in "No se pudo quitar la ubicación simulada (error \(code))." },
            operation: clear_simulated_location
        ) {
            endBackgroundTask()
            LocationSimulationSession.shared.stop()
            locationConnectionNotice = nil
        }
    }

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func startResendLoop(with coordinate: CLLocationCoordinate2D) {
        simulatedCoordinate = coordinate
        LocationSimulationSession.shared.startResending(at: coordinate) {
            LocationSimulationCommandQueue.shared.async {
                _ = locationUpdateCode(for: coordinate)
            }
        }
    }

    private func stopResendLoop() {
        LocationSimulationSession.shared.pauseResending()
        simulatedCoordinate = nil
    }

    private func cancelRoutePlayback(resetMarker: Bool) {
        RoutePlayer.shared.stop()
        if resetMarker {
            routePlaybackCoordinate = nil
        }
    }

    /// Acción de un enlace del widget o de un intent.
    private func handleAppAction() {
        guard let action = AppActionCenter.shared.take() else { return }
        switch action {
        case .showMap:
            break
        case .favorites:
            showBookmarks = true
        case .newRoute:
            if !isRouteRunning && !isWaitingDeparture { showRouteSearch = true }
        case .lastLocation:
            guard let last = TripHistoryStore.shared.entries.first(where: { $0.kind == .point }) else {
                alertTitle = "Sin ubicaciones recientes"
                alertMessage = "Aún no has simulado ningún punto."
                showAlert = true
                return
            }
            simulateFromWidget(last.start.coordinate)
        case .point(let coordinate):
            simulateFromWidget(coordinate)
        }
    }

    /// Simula un punto elegido en el widget (lo ha pedido el usuario al tocarlo).
    private func simulateFromWidget(_ coordinate: CLLocationCoordinate2D) {
        guard !isRouteRunning, !isWaitingDeparture else { return }
        applySelection(coordinate)
        Task { @MainActor in
            // La vista puede estar recién creada (arranque desde el widget).
            var waited = 0.0
            while isBusy && waited < 5 { try? await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
            simulate()
        }
    }

    private func applySelection(_ coordinate: CLLocationCoordinate2D) {
        guard !isRouteRunning, !isWaitingDeparture else { return }
        if hasRouteContext {
            resetRouteSelection()
        }
        self.coordinate = coordinate
    }

    private func resetRouteSelection() {
        ScheduledDeparture.shared.cancel()
        routeLoadTask?.cancel()
        routeLoadTask = nil
        routeSpeedPrefetchTask?.cancel()
        routeSpeedPrefetchTask = nil
        routeRequestID = UUID()
        setRoutePlan(nil)
        routeStartSelection = nil
        routeEndSelection = nil
        routeSteps = []
        importedRouteCoordinates = nil
        routeMotionPlan = nil
        speedLimitStatus = nil
        routePlaybackCoordinate = nil
        isLoadingRoute = false
        isPrefetchingRouteSpeeds = false
    }

    private func refreshRoute() {
        routeLoadTask?.cancel()
        routeSpeedPrefetchTask?.cancel()
        setRoutePlan(nil)
        routeMotionPlan = nil
        speedLimitStatus = nil

        guard let routeStart = routeStartSelection?.coordinate,
              let routeEnd = routeEndSelection?.coordinate else {
            isLoadingRoute = false
            isPrefetchingRouteSpeeds = false
            return
        }

        let requestID = UUID()
        routeRequestID = requestID
        isLoadingRoute = true
        isPrefetchingRouteSpeeds = false

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: routeStart))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: routeEnd))
        request.requestsAlternateRoutes = false
        let profile = currentRouteProfile
        request.transportType = profile.routeTransportType
        importedRouteCoordinates = nil
        routeSteps = []

        routeLoadTask = Task {
            do {
                var found = try? await MKDirections(request: request).calculate().routes.first
                if found == nil, let fallbackType = profile.fallbackTransportType {
                    // Bici: si Apple no da ruta en bici, se usa la ruta a pie.
                    request.transportType = fallbackType
                    found = try await MKDirections(request: request).calculate().routes.first
                }
                guard !Task.isCancelled else { return }
                guard let route = found else {
                    throw NSError(
                        domain: "RouteSimulation",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "No se encontró ninguna ruta para \(profile.mode.title.lowercased())."]
                    )
                }
                var stepStart: CLLocationDistance = 0
                var steps: [RouteStepInfo] = []
                for step in route.steps {
                    steps.append(RouteStepInfo(instruction: step.instructions, startDistance: stepStart))
                    stepStart += step.distance
                }

                let displayCoordinates = sampledRouteCoordinates(
                    from: route.polyline.coordinateArray,
                    targetDistance: RouteSimulationDefaults.pathSamplingDistance
                )
                let routePlan = RouteSimulationPlan(
                    displayCoordinates: displayCoordinates,
                    distance: route.distance,
                    expectedTravelTime: route.expectedTravelTime
                )

                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    self.setRoutePlan(routePlan)
                    routeSteps = steps
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = true
                    if let routePolyline {
                        position = .rect(routePolyline.boundingMapRect)
                    }
                }

                let fallbackSpeed = route.expectedTravelTime > 0
                    ? route.distance / route.expectedTravelTime
                    : 13.4

                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    planRouteSpeeds(displayCoordinates: displayCoordinates, fallbackSpeed: fallbackSpeed, requestID: requestID)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = false
                }
            } catch {
                await MainActor.run {
                    guard routeRequestID == requestID else { return }
                    isLoadingRoute = false
                    isPrefetchingRouteSpeeds = false
                    alertTitle = "Error en la ruta"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    /// Reproducción a 1 Hz con RoutePlayer (Services/Motion). El primer punto
    /// ya se ha enviado en simulateRoute().
    /// 1) Plan inmediato con la velocidad alternativa (la ruta se puede
    ///    reproducir ya). 2) En segundo plano, límites de OpenStreetMap; al
    ///    llegar, se sustituye el plan, también si la ruta ya está en marcha.
    private func planRouteSpeeds(displayCoordinates: [CLLocationCoordinate2D], fallbackSpeed: CLLocationSpeed, requestID: UUID) {
        routeSpeedPrefetchTask?.cancel()
        routeFallbackSpeed = fallbackSpeed
        let profile = currentRouteProfile
        let quick = quickMotionPlan(displayCoordinates: displayCoordinates, fallbackSpeedMetersPerSecond: fallbackSpeed, profile: profile)
        routeMotionPlan = quick
        isPrefetchingRouteSpeeds = false
        logRoutePlan(phase: "quick", plan: quick, report: nil)
        if RoutePlayer.shared.isActive && simulationSession.routeCoordinates != nil {
            RoutePlayer.shared.replacePlan(quick)
        }

        // Andar, bici y personalizado no usan límites de vía.
        guard profile.speedLimitFactor != nil else {
            speedLimitStatus = nil
            return
        }
        speedLimitStatus = String(format: "Cargando límites de velocidad… (provisional: %.0f km/h)", fallbackSpeed * profile.fallbackSpeedFactor * 3.6)

        routeSpeedPrefetchTask = Task.detached(priority: .utility) {
            let (full, report) = await osmMotionPlan(
                displayCoordinates: displayCoordinates,
                fallbackSpeedMetersPerSecond: fallbackSpeed,
                profile: profile
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard routeRequestID == requestID else { return }
                logRoutePlan(phase: "osm", plan: full, report: report)
                routeMotionPlan = full
                if RoutePlayer.shared.isActive && simulationSession.routeCoordinates != nil {
                    RoutePlayer.shared.replacePlan(full)
                }
                if report.ways == 0 {
                    speedLimitStatus = String(format: "Sin límites de OpenStreetMap (no responde): velocidad media %.0f km/h", fallbackSpeed * profile.fallbackSpeedFactor * 3.6)
                } else if report.chunksFailed > 0 {
                    speedLimitStatus = "Límites de velocidad en parte de la ruta (\(report.chunks - report.chunksFailed)/\(report.chunks) tramos)"
                } else {
                    speedLimitStatus = "Límites de velocidad de OpenStreetMap aplicados"
                }
            }
        }
    }

    /// Cambio de modo, velocidad personalizada o paradas: recalcula la ruta
    /// (si cambia el tipo de vía de MapKit) o solo las velocidades.
    private func routeSettingsChanged(routeChanges: Bool) {
        guard routePlan != nil || importedRouteCoordinates != nil else { return }
        if let imported = importedRouteCoordinates {
            let requestID = UUID()
            routeRequestID = requestID
            planRouteSpeeds(displayCoordinates: imported, fallbackSpeed: routeFallbackSpeed, requestID: requestID)
        } else if routeChanges {
            guard !RoutePlayer.shared.isActive else { return }
            refreshRoute()
        } else if let coordinates = routePlan?.displayCoordinates {
            let requestID = UUID()
            routeRequestID = requestID
            planRouteSpeeds(displayCoordinates: coordinates, fallbackSpeed: routeFallbackSpeed, requestID: requestID)
        }
    }

    // MARK: - Salida programada

    private func scheduleDeparture(at date: Date) {
        guard let start = routeStartSelection, let end = routeEndSelection else { return }
        ScheduledDeparture.shared.schedule(ScheduledTrip(
            date: date,
            start: ScheduledEndpoint(title: start.title, latitude: start.coordinate.latitude, longitude: start.coordinate.longitude),
            end: ScheduledEndpoint(title: end.title, latitude: end.coordinate.latitude, longitude: end.coordinate.longitude),
            mode: routeModeRaw
        ))
        parkAtScheduledOrigin()
    }

    /// Simula en el origen hasta la hora de salida: mantiene Spoof viva en
    /// segundo plano. Con solo datos móviles se hace ya el truco del modo avión.
    private func parkAtScheduledOrigin() {
        guard let origin = scheduled.trip?.start.coordinate ?? routeStartSelection?.coordinate else { return }
        if simulationSession.isActive {
            performSimulate(origin)
        } else if ConnectFlow.shared.shouldUseAirplaneFlow() {
            ConnectFlow.shared.begin(coordinate: origin)
        } else {
            performSimulate(origin)
        }
    }

    /// Tras un cierre de la app: vuelve a calcular la ruta guardada.
    private func restoreScheduledRouteIfNeeded() {
        guard let trip = scheduled.trip, routePlan == nil, !isLoadingRoute else { return }
        routeModeRaw = trip.mode
        routeStartSelection = RouteSearchSelection(title: trip.start.title, coordinate: trip.start.coordinate)
        routeEndSelection = RouteSearchSelection(title: trip.end.title, coordinate: trip.end.coordinate)
        refreshRoute()
    }

    /// Arranca la ruta programada en cuanto el plan esté listo (máx. 60 s).
    private func startScheduledRoute() {
        Task { @MainActor in
            var waited = 0.0
            while (routeMotionPlan == nil || routePlan == nil || isBusy || isLoadingRoute) && waited < 60 {
                try? await Task.sleep(for: .milliseconds(500)); waited += 0.5
            }
            guard routeMotionPlan != nil, routePlan != nil, !routePlayer.isActive else {
                DiagnosticLog.shared.log("schedule", ["step": "start_failed", "waited_s": Int(waited)])
                return
            }
            ScheduledDeparture.shared.departed()
            simulateRoute()
        }
    }

    private func startRoutePlayback(routeID: UUID, plan: MotionPlan) {
        let ip = deviceIP
        let pairing = pairingFilePath
        if let start = routeStartSelection, let end = routeEndSelection {
            let isCustom = routeModeRaw == TransportMode.custom.rawValue
            TripHistoryStore.shared.routeStarted(
                start: ScheduledEndpoint(title: start.title, latitude: start.coordinate.latitude, longitude: start.coordinate.longitude),
                end: ScheduledEndpoint(title: end.title, latitude: end.coordinate.latitude, longitude: end.coordinate.longitude),
                mode: routeModeRaw,
                customKmh: isCustom ? routeCustomKmh : nil,
                customBase: isCustom ? routeCustomBaseRaw : nil,
                distance: plan.distance,
                plannedDuration: plan.duration
            )
        }
        RoutePlayer.shared.start(
            plan: plan,
            send: { coordinate in
                guard LocationSimulationSession.shared.isCurrentRoute(routeID) else { return 0 }
                return simulate_location(ip, coordinate.latitude, coordinate.longitude, pairing)
            },
            onFinish: { lastCoordinate in
                guard LocationSimulationSession.shared.isCurrentRoute(routeID) else { return }
                // La ruta ha terminado: se queda en el destino con el reenvío de 4 s.
                LocationSimulationSession.shared.clearRoute()
                routePlaybackCoordinate = lastCoordinate
                startResendLoop(with: lastCoordinate)
            },
            onFailure: { code, lastSuccessfulCoordinate in
                guard LocationSimulationSession.shared.isCurrentRoute(routeID) else { return }
                routePlaybackCoordinate = lastSuccessfulCoordinate
                LocationSimulationSession.shared.clearRoute()
                if let lastSuccessfulCoordinate {
                    startResendLoop(with: lastSuccessfulCoordinate)
                }
                alertTitle = "Error en la simulación de ruta"
                alertMessage = "No se pudo continuar la simulación de ruta (error \(code))."
                connectionErrorMessage = "Código \(code): no se pudo continuar la simulación de ruta."
                locationConnectionNotice = nil
                showAlert = true
            }
        )
    }

    private func sendLocationUpdate(for coordinate: CLLocationCoordinate2D) async -> Int32 {
        await withCheckedContinuation { continuation in
            LocationSimulationCommandQueue.shared.async {
                continuation.resume(returning: locationUpdateCode(for: coordinate))
            }
        }
    }

    private func locationUpdateCode(for coordinate: CLLocationCoordinate2D) -> Int32 {
        simulate_location(deviceIP, coordinate.latitude, coordinate.longitude, pairingFilePath)
    }
}

private struct RouteSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let initialStart: RouteSearchSelection?
    let initialEnd: RouteSearchSelection?
    let onApply: (RouteSearchSelection, RouteSearchSelection) -> Void

    @StateObject private var startCompleter = LocationSearchCompleter()
    @StateObject private var endCompleter = LocationSearchCompleter()
    @State private var startQuery: String
    @State private var endQuery: String
    @State private var startSelection: RouteSearchSelection?
    @State private var endSelection: RouteSearchSelection?
    @State private var isResolvingSelection = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: RouteSearchField?

    init(
        initialStart: RouteSearchSelection?,
        initialEnd: RouteSearchSelection?,
        onApply: @escaping (RouteSearchSelection, RouteSearchSelection) -> Void
    ) {
        self.initialStart = initialStart
        self.initialEnd = initialEnd
        self.onApply = onApply
        _startQuery = State(initialValue: initialStart?.title ?? "")
        _endQuery = State(initialValue: initialEnd?.title ?? "")
        _startSelection = State(initialValue: initialStart)
        _endSelection = State(initialValue: initialEnd)
    }

    private var activeResults: [MKLocalSearchCompletion] {
        switch focusedField {
        case .start:
            return startCompleter.results
        case .end:
            return endCompleter.results
        case .none:
            return []
        }
    }

    private var canApply: Bool {
        startSelection != nil && endSelection != nil && !isResolvingSelection
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                routeField(
                    title: "Inicio".localized,
                    icon: "circle.fill",
                    tint: .green,
                    text: $startQuery,
                    selection: startSelection,
                    field: .start
                )

                routeField(
                    title: "Destino".localized,
                    icon: "flag.checkered.circle.fill",
                    tint: .red,
                    text: $endQuery,
                    selection: endSelection,
                    field: .end
                )

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if isResolvingSelection {
                    ProgressView("Buscando el lugar…")
                        .font(.footnote)
                } else if !activeResults.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(activeResults.enumerated()), id: \.element) { index, result in
                                Button {
                                    resolve(result)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.title)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if !result.subtitle.isEmpty {
                                            Text(result.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 12)
                                }
                                .buttonStyle(.plain)

                                if index < activeResults.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                } else {
                    Text("Busca un origen y un destino para crear la ruta.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Simular ruta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Usar ruta") {
                        guard let startSelection, let endSelection else { return }
                        onApply(startSelection, endSelection)
                        dismiss()
                    }
                    .disabled(!canApply)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if startSelection == nil {
                focusedField = .start
            } else if endSelection == nil {
                focusedField = .end
            }
        }
    }

    private func routeField(
        title: String,
        icon: String,
        tint: Color,
        text: Binding<String>,
        selection: RouteSearchSelection?,
        field: RouteSearchField
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(tint)

                TextField(title, text: text)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: field)
                    .submitLabel(field == .start ? .next : .done)
                    .onChange(of: text.wrappedValue) { _, newValue in
                        errorMessage = nil
                        update(query: newValue, for: field)
                    }
                    .onSubmit {
                        if field == .start {
                            focusedField = .end
                        } else {
                            focusedField = nil
                        }
                    }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)

            if let selection {
                Text(String(format: "%.5f, %.5f", selection.coordinate.latitude, selection.coordinate.longitude))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func update(query: String, for field: RouteSearchField) {
        switch field {
        case .start:
            if query != startSelection?.title {
                startSelection = nil
            }
            startCompleter.update(query: query)
        case .end:
            if query != endSelection?.title {
                endSelection = nil
            }
            endCompleter.update(query: query)
        }
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        let field = focusedField ?? .start
        let request = MKLocalSearch.Request(completion: completion)
        isResolvingSelection = true
        errorMessage = nil

        MKLocalSearch(request: request).start { response, error in
            DispatchQueue.main.async {
                isResolvingSelection = false

                guard let item = response?.mapItems.first else {
                    errorMessage = error?.localizedDescription ?? "No se pudo encontrar ese lugar."
                    return
                }

                let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = name.isEmpty ? completion.title : name
                let selection = RouteSearchSelection(title: title, coordinate: item.placemark.coordinate)

                switch field {
                case .start:
                    startSelection = selection
                    startQuery = title
                    startCompleter.results = []
                    focusedField = .end
                case .end:
                    endSelection = selection
                    endQuery = title
                    endCompleter.results = []
                    focusedField = nil
                }
            }
        }
    }
}

// MARK: - Bookmarks Sheet

struct BookmarksView: View {
    @Binding var bookmarks: [LocationBookmark]
    @ObservedObject var routes: RouteFavoritesStore
    let onSelect: (LocationBookmark) -> Void
    let onDelete: (IndexSet) -> Void
    let onSelectRoute: (RouteFavorite) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if bookmarks.isEmpty && routes.favorites.isEmpty {
                    ContentUnavailableView(
                        "Sin favoritos",
                        systemImage: "star.slash",
                        description: Text("Guarda un punto con el icono de marcador o una ruta con la estrella de «Cómo llegar».")
                    )
                } else {
                    List {
                        if !bookmarks.isEmpty {
                            Section("Lugares") {
                                ForEach(bookmarks) { bookmark in
                                    Button {
                                        onSelect(bookmark)
                                    } label: {
                                        Label {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(bookmark.name).foregroundStyle(.primary)
                                                Text(String(format: "%.6f, %.6f", bookmark.latitude, bookmark.longitude))
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(.secondary)
                                            }
                                        } icon: {
                                            Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
                                        }
                                    }
                                }
                                .onDelete(perform: onDelete)
                            }
                        }
                        if !routes.favorites.isEmpty {
                            Section("Rutas") {
                                ForEach(routes.favorites) { favorite in
                                    Button {
                                        onSelectRoute(favorite)
                                    } label: {
                                        Label {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(favorite.name).foregroundStyle(.primary).lineLimit(2)
                                                Text(Self.routeDetail(favorite))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        } icon: {
                                            Image(systemName: favorite.transportMode.systemImage).foregroundStyle(.blue)
                                        }
                                    }
                                }
                                .onDelete { routes.remove(atOffsets: $0) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Favoritos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !bookmarks.isEmpty || !routes.favorites.isEmpty {
                    EditButton()
                }
            }
        }
    }

    private static func routeDetail(_ favorite: RouteFavorite) -> String {
        var text = favorite.transportMode.title
        if let kmh = favorite.customKmh { text += " · \(Int(kmh)) km/h" }
        return text
    }
}
