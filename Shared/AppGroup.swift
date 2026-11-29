//
//  AppGroup.swift
//  Spoof (app y SpoofWidget)
//
//  Contenedor compartido entre la app y sus extensiones.
//
//  En el proyecto el grupo es "group.com.spoof.geo", pero SideStore, al
//  firmar con una cuenta gratuita, lo registra con el ID del equipo al final
//  ("group.com.spoof.geo.<TEAMID>"; ver FetchProvisioningProfilesOperation,
//  adjustedGroupIdentifier). Por eso el identificador real se lee del perfil
//  de aprovisionamiento que SideStore incrusta en cada bundle.
//

import Foundation

enum AppGroup {
    static let baseIdentifier = "group.com.spoof.geo"

    /// Identificador real del App Group (o nil si la firma no lo incluye).
    static let identifier: String? = {
        let candidates = provisionedGroups() + [baseIdentifier]
        return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    static var containerURL: URL? {
        identifier.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }

    static var defaults: UserDefaults? {
        identifier.flatMap { UserDefaults(suiteName: $0) }
    }

    /// Grupos de "com.apple.security.application-groups" del perfil
    /// embedded.mobileprovision de este bundle que empiezan por el base.
    private static func provisionedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else {
            return []
        }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups.filter { $0.hasPrefix(baseIdentifier) }
    }
}
