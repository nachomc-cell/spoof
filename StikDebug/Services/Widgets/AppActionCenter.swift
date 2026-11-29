//
//  AppActionCenter.swift
//  Spoof
//
//  Acciones que llegan de fuera (enlaces wpx://widget/… del widget e intents
//  que abren la app) y que atiende MapSelectionView.
//

import Combine
import CoreLocation
import Foundation
import UIKit

enum AppAction: Equatable {
    case showMap
    case favorites
    case newRoute
    case lastLocation
    case point(CLLocationCoordinate2D)

    static func == (lhs: AppAction, rhs: AppAction) -> Bool {
        switch (lhs, rhs) {
        case (.showMap, .showMap), (.favorites, .favorites), (.newRoute, .newRoute), (.lastLocation, .lastLocation):
            return true
        case let (.point(a), .point(b)):
            return a.latitude == b.latitude && a.longitude == b.longitude
        default:
            return false
        }
    }
}

final class AppActionCenter: ObservableObject {
    static let shared = AppActionCenter()

    /// Acción pendiente; la vista la consume con take().
    @Published private(set) var pending: AppAction?

    private init() {
        let center = NotificationCenter.default
        // Intents que abren la app: dejan la acción en el App Group.
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.consumeStoredAction()
        }
        center.addObserver(forName: .spoofAppActionRequested, object: nil, queue: .main) { [weak self] _ in
            self?.consumeStoredAction()
        }
    }

    /// wpx://widget/<map|route|favorites|new-route|last|point?lat=&lon=>
    func handle(_ url: URL) {
        let action = url.lastPathComponent
        DiagnosticLog.shared.log("widget", ["step": "link", "action": action])
        switch action {
        case "favorites": pending = .favorites
        case "new-route": pending = .newRoute
        case "last": pending = .lastLocation
        case "point":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let lat = items.first(where: { $0.name == "lat" })?.value.flatMap(Double.init),
               let lon = items.first(where: { $0.name == "lon" })?.value.flatMap(Double.init),
               CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: lat, longitude: lon)) {
                pending = .point(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        default:
            pending = .showMap
        }
    }

    func take() -> AppAction? {
        defer { pending = nil }
        return pending
    }

    private func consumeStoredAction() {
        guard let action = SpoofSharedStore.takePendingAction() else { return }
        DiagnosticLog.shared.log("widget", ["step": "intent", "action": action])
        switch action {
        case "favorites": pending = .favorites
        case "last": pending = .lastLocation
        default: pending = .showMap
        }
    }
}
