//
//  SpoofWidgetBundle.swift
//  SpoofWidget
//
//  Extensión de widgets de Spoof (Fase 3, paso 2).
//

import SwiftUI
import WidgetKit

@main
struct SpoofWidgetBundle: WidgetBundle {
    var body: some Widget {
        SpoofStatusWidget()
        SpoofLiveActivity()
    }
}

struct SpoofStatusWidget: Widget {
    static let kind = "SpoofStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
        }
        .configurationDisplayName("Spoof")
        .description("Estado de la simulación y accesos rápidos.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}
