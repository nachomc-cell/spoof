//
//  SigningInfo.swift
//  Spoof
//
//  Caducidad de la firma: se lee del perfil de aprovisionamiento que
//  SideStore incrusta en la app (embedded.mobileprovision, un plist dentro
//  de una firma CMS). Con Apple ID gratuito caduca a los 7 días.
//

import Foundation

struct SigningInfo {
    let expirationDate: Date
    let creationDate: Date?
    let teamName: String?

    var daysLeft: Double { expirationDate.timeIntervalSinceNow / 86_400 }

    static func current() -> SigningInfo? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // El plist va en claro dentro del contenedor CMS.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let expiration = plist["ExpirationDate"] as? Date else { return nil }
        return SigningInfo(
            expirationDate: expiration,
            creationDate: plist["CreationDate"] as? Date,
            teamName: plist["TeamName"] as? String
        )
    }
}
