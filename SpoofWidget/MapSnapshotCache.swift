//
//  MapSnapshotCache.swift
//  SpoofWidget
//
//  Mapas estáticos para los widgets mediano y grande (MKMapSnapshotter).
//
//  El mapa base (con la ruta dibujada si la hay) se guarda en disco por
//  clave: zona + tamaño + ruta. Solo cambia la marca (pin o posición actual),
//  que se pinta encima en cada refresco usando la misma proyección, así que
//  no hay que pedir un mapa nuevo cada vez.
//

import MapKit
import UIKit

enum MapSnapshotCache {
    /// Qué se pinta encima del mapa base.
    enum Marker {
        case pin(CLLocationCoordinate2D)
        case position(CLLocationCoordinate2D)
        case none
    }

    static let spain = CLLocationCoordinate2D(latitude: 40.2, longitude: -3.7)

    /// Mapa centrado en un punto (span en metros).
    static func pointMap(center: CLLocationCoordinate2D, meters: Double, size: CGSize, marker: Marker) async -> UIImage? {
        let rect = mapRect(center: center, meters: meters, size: size)
        let key = String(format: "p_%.4f_%.4f_%.0f_%.0fx%.0f", center.latitude, center.longitude, meters, size.width, size.height)
        return await image(key: key, rect: rect, size: size, path: [], marker: marker)
    }

    /// Mapa que encuadra la ruta completa.
    static func routeMap(path: [CLLocationCoordinate2D], size: CGSize, marker: Marker) async -> UIImage? {
        guard let first = path.first else { return nil }
        var minX = Double.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX
        for coordinate in path {
            let p = MKMapPoint(coordinate)
            minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        var rect = MKMapRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        rect = rect.insetBy(dx: -rect.width * 0.15 - 500, dy: -rect.height * 0.15 - 500)
        rect = fitAspect(rect, to: size)
        let last = path.last ?? first
        let key = String(format: "r_%.4f_%.4f_%.4f_%.4f_%d_%.0fx%.0f",
                         first.latitude, first.longitude, last.latitude, last.longitude, path.count, size.width, size.height)
        return await image(key: key, rect: rect, size: size, path: path, marker: marker)
    }

    // MARK: - Interno

    private static func mapRect(center: CLLocationCoordinate2D, meters: Double, size: CGSize) -> MKMapRect {
        let pointsPerMeter = MKMapPointsPerMeterAtLatitude(center.latitude)
        let side = meters * pointsPerMeter
        let c = MKMapPoint(center)
        return fitAspect(MKMapRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side), to: size)
    }

    /// Ensancha el rectángulo para que tenga la proporción de la imagen (así
    /// la proyección lineal coincide exactamente con el mapa generado).
    private static func fitAspect(_ rect: MKMapRect, to size: CGSize) -> MKMapRect {
        let aspect = size.width / max(size.height, 1)
        var r = rect
        if r.width / r.height < aspect {
            let w = r.height * aspect
            r = MKMapRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
        } else {
            let h = r.width / aspect
            r = MKMapRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        }
        return r
    }

    private static func project(_ coordinate: CLLocationCoordinate2D, rect: MKMapRect, size: CGSize) -> CGPoint {
        let p = MKMapPoint(coordinate)
        return CGPoint(x: (p.x - rect.minX) / rect.width * size.width,
                       y: (p.y - rect.minY) / rect.height * size.height)
    }

    private static var directory: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("MapSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func image(key: String, rect: MKMapRect, size: CGSize, path: [CLLocationCoordinate2D], marker: Marker) async -> UIImage? {
        let scale: CGFloat = 2
        let file = directory?.appendingPathComponent(key + ".png")
        var base: UIImage?
        if let file, let data = try? Data(contentsOf: file) {
            base = UIImage(data: data, scale: scale)
        }
        if base == nil {
            base = await snapshot(rect: rect, size: size, scale: scale, path: path)
            if let base, let file, let data = base.pngData() {
                try? data.write(to: file, options: .atomic)
                pruneCache(keeping: file)
            }
        }
        guard let base else { return nil }
        return drawMarker(marker, on: base, rect: rect, size: size)
    }

    private static func snapshot(rect: MKMapRect, size: CGSize, scale: CGFloat, path: [CLLocationCoordinate2D]) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = size
        options.traitCollection = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(displayScale: scale)
        ])
        options.pointOfInterestFilter = .excludingAll
        let snapshotter = MKMapSnapshotter(options: options)
        guard let snapshot = try? await snapshotter.start() else { return nil }
        guard path.count > 1 else { return snapshot.image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            snapshot.image.draw(at: .zero)
            let cg = context.cgContext
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            let points = path.map { project($0, rect: rect, size: size) }
            for (width, color) in [(6.0, UIColor.black.withAlphaComponent(0.35)), (3.5, UIColor.systemBlue)] {
                cg.setLineWidth(width)
                cg.setStrokeColor(color.cgColor)
                cg.addLines(between: points)
                cg.strokePath()
            }
        }
    }

    private static func drawMarker(_ marker: Marker, on base: UIImage, rect: MKMapRect, size: CGSize) -> UIImage {
        let coordinate: CLLocationCoordinate2D
        let color: UIColor
        switch marker {
        case .none: return base
        case .pin(let c): coordinate = c; color = .systemGreen
        case .position(let c): coordinate = c; color = .systemBlue
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            base.draw(at: .zero)
            let cg = context.cgContext
            let p = project(coordinate, rect: rect, size: size)
            // Aros de "pulso" alrededor del punto.
            for (radius, alpha) in [(26.0, 0.12), (17.0, 0.22)] {
                cg.setFillColor(color.withAlphaComponent(alpha).cgColor)
                cg.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
            }
            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
            cg.setFillColor(color.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 5.5, y: p.y - 5.5, width: 11, height: 11))
        }
    }

    /// Se guardan como mucho 12 mapas.
    private static func pruneCache(keeping: URL) {
        guard let dir = directory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        guard files.count > 12 else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(12) where file != keeping {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
