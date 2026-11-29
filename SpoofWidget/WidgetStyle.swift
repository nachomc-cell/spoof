//
//  WidgetStyle.swift
//  SpoofWidget
//
//  Colores, fondos y formatos comunes.
//

import AppIntents
import SwiftUI
import WidgetKit

enum WidgetStyle {
    static let fixedColor = Color.green
    static let routeColor = Color.blue
    static let inactiveColor = Color.gray

    static func background(for state: SpoofSharedState) -> LinearGradient {
        let colors: [Color]
        if !state.isActive {
            colors = [Color(white: 0.13), Color(white: 0.08)]
        } else if state.mode == .route {
            colors = [Color(red: 0.08, green: 0.16, blue: 0.38), Color(red: 0.20, green: 0.09, blue: 0.34)]
        } else {
            colors = [Color(red: 0.05, green: 0.27, blue: 0.20), Color(red: 0.05, green: 0.15, blue: 0.30)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func accent(for state: SpoofSharedState) -> Color {
        guard state.isActive else { return inactiveColor }
        return state.mode == .route ? routeColor : fixedColor
    }

    /// "2h 15m" / "15m"
    static func elapsed(from start: Date?, to now: Date) -> String {
        guard let start else { return "—" }
        let minutes = max(0, Int(now.timeIntervalSince(start) / 60))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func kilometers(_ km: Double?) -> String {
        guard let km else { return "—" }
        return km >= 10 ? "\(Int(km.rounded())) km" : String(format: "%.1f km", km)
    }

    static func speed(_ kmh: Double?) -> String {
        guard let kmh else { return "—" }
        return "\(Int(kmh.rounded())) km/h"
    }

    static func coordinates(_ state: SpoofSharedState) -> String {
        guard let lat = state.latitude, let lon = state.longitude else { return "" }
        return String(format: "%.5f, %.5f", lat, lon)
    }

    static func transportSymbol(_ mode: String?) -> String {
        switch mode {
        case "walk": return "figure.walk"
        case "bike": return "bicycle"
        case "bus": return "bus.fill"
        case "custom": return "speedometer"
        default: return "car.fill"
        }
    }

    static func transportEmoji(_ mode: String?) -> String {
        switch mode {
        case "walk": return "🚶"
        case "bike": return "🚴"
        case "bus": return "🚌"
        default: return "🚗"
        }
    }

    static func transportName(_ mode: String?) -> String {
        switch mode {
        case "walk": return "Andar"
        case "bike": return "Bici"
        case "bus": return "Bus"
        case "custom": return "Personalizado"
        default: return "Coche"
        }
    }

    static func link(for state: SpoofSharedState) -> URL {
        guard state.isActive else { return SpoofWidgetLink.map }
        return state.mode == .route ? SpoofWidgetLink.route : SpoofWidgetLink.map
    }
}

extension Font {
    /// SF Rounded para números y estadísticas.
    static func rounded(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
        .system(style, design: .rounded, weight: weight)
    }
}

/// Barra de progreso fina.
struct ProgressBar: View {
    let value: Double
    var color: Color = .blue
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(color.gradient)
                    .frame(width: max(height, proxy.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// Pin con aros alrededor (simulación de punto activa).
struct PulsingPin: View {
    var size: CGFloat = 40
    var color: Color = .green

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.15)).frame(width: size, height: size)
            Circle().stroke(color.opacity(0.45), lineWidth: 1.5).frame(width: size * 0.72, height: size * 0.72)
            Image(systemName: "mappin.circle.fill")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white, color)
        }
    }
}

/// Botón de acción (App Intent) con estilo de cápsula.
struct IntentCapsule<I: AppIntent>: View {
    let title: String
    let systemImage: String
    let intent: I
    var tint: Color = .white

    var body: some View {
        Button(intent: intent) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 7)
        .background(tint.opacity(0.18), in: Capsule())
    }
}

/// Enlace que abre la app con estilo de cápsula.
struct LinkCapsule: View {
    let title: String
    let systemImage: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.white.opacity(0.12), in: Capsule())
        }
    }
}

/// Mapa estático o, si aún no hay, un fondo neutro.
struct MapImage: View {
    let image: UIImage?

    var body: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(.white.opacity(0.08))
                .overlay(Image(systemName: "map").foregroundStyle(.secondary))
        }
    }
}
