//
//  StatusWidgetViews.swift
//  SpoofWidget
//
//  Vistas del widget de estado para cada tamaño.
//

import SwiftUI
import WidgetKit

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallView(entry: entry)
            case .systemMedium: MediumView(entry: entry)
            case .systemLarge: LargeView(entry: entry)
            case .accessoryCircular: CircularView(state: entry.state)
            case .accessoryRectangular: RectangularView(entry: entry)
            default: SmallView(entry: entry)
            }
        }
        .widgetURL(WidgetStyle.link(for: entry.state))
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular {
                Color.clear
            } else {
                WidgetStyle.background(for: entry.state)
            }
        }
    }
}

// MARK: - Pequeño

private struct SmallView: View {
    let entry: StatusEntry
    private var state: SpoofSharedState { entry.state }

    var body: some View {
        if !state.isActive {
            VStack(spacing: 8) {
                Image("SpoofLogo")
                    .resizable().scaledToFit().frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .saturation(0).opacity(0.45)
                Text("Inactivo").font(.subheadline.weight(.medium)).foregroundStyle(Color(white: 0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.mode == .route {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: WidgetStyle.transportSymbol(state.transportMode))
                    Spacer()
                    if state.isPaused == true {
                        Image(systemName: "pause.fill").foregroundStyle(.yellow)
                    }
                    Text("\(Int(((state.routeProgress ?? 0) * 100).rounded()))%").font(.rounded(.caption))
                }
                .foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 0)
                Text("→ \(state.routeDestination ?? "Destino")")
                    .font(.headline).foregroundStyle(.white).lineLimit(2)
                ProgressBar(value: state.routeProgress ?? 0, color: .cyan)
                Text(WidgetStyle.speed(state.routeSpeed))
                    .font(.rounded(.title3, weight: .bold)).foregroundStyle(.white)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                PulsingPin(size: 42, color: WidgetStyle.fixedColor)
                Spacer(minLength: 0)
                Text(state.locationName ?? "Ubicación simulada")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                Label(WidgetStyle.elapsed(from: state.startTime, to: entry.date), systemImage: "timer")
                    .font(.rounded(.subheadline)).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Mediano

private struct MediumView: View {
    let entry: StatusEntry
    private var state: SpoofSharedState { entry.state }

    var body: some View {
        if !state.isActive {
            HStack(spacing: 14) {
                VStack(spacing: 8) {
                    Image("SpoofLogo")
                        .resizable().scaledToFit().frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .saturation(0).opacity(0.45)
                    Text("Inactivo").font(.subheadline.weight(.medium)).foregroundStyle(Color(white: 0.7))
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 8) {
                    LinkCapsule(title: "Última ubicación", systemImage: "clock.arrow.circlepath", url: SpoofWidgetLink.last)
                    LinkCapsule(title: "Favoritos", systemImage: "bookmark.fill", url: SpoofWidgetLink.favorites)
                    LinkCapsule(title: "Nueva ruta", systemImage: "point.topleft.down.curvedto.point.bottomright.up", url: SpoofWidgetLink.newRoute)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
            }
        } else if state.mode == .route {
            RouteSummary(entry: entry, compact: true)
        } else {
            HStack(spacing: 12) {
                MapImage(image: entry.map)
                    .frame(width: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.locationName ?? "Ubicación simulada")
                        .font(.headline).foregroundStyle(.white).lineLimit(2)
                    Text(WidgetStyle.coordinates(state))
                        .font(.rounded(.caption2, weight: .regular)).foregroundStyle(.white.opacity(0.65))
                    Label(WidgetStyle.elapsed(from: state.startTime, to: entry.date), systemImage: "timer")
                        .font(.rounded(.subheadline)).foregroundStyle(.white.opacity(0.85))
                    Spacer(minLength: 0)
                    IntentCapsule(title: "Detener", systemImage: "stop.fill", intent: StopSimulationIntent(), tint: .red)
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Ruta activa: cabecera, progreso, datos y botones (mediano y grande).
private struct RouteSummary: View {
    let entry: StatusEntry
    let compact: Bool
    private var state: SpoofSharedState { entry.state }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            HStack(spacing: 6) {
                Image(systemName: WidgetStyle.transportSymbol(state.transportMode))
                Text("Ruta → \(state.routeDestination ?? "Destino")").lineLimit(1)
                Spacer(minLength: 0)
                if state.isPaused == true {
                    Text("En pausa").font(.caption2.weight(.bold)).foregroundStyle(.yellow)
                }
            }
            .font(compact ? .subheadline.weight(.semibold) : .headline).foregroundStyle(.white)

            VStack(spacing: 3) {
                ProgressBar(value: state.routeProgress ?? 0, color: .cyan, height: 7)
                HStack {
                    Text(state.routeOrigin ?? "Origen").lineLimit(1)
                    Spacer()
                    Text("\(Int(((state.routeProgress ?? 0) * 100).rounded()))%").font(.rounded(.caption2))
                    Spacer()
                    Text(state.routeDestination ?? "Destino").lineLimit(1)
                }
                .font(.caption2).foregroundStyle(.white.opacity(0.7))
            }

            HStack {
                stat(WidgetStyle.speed(state.routeSpeed), "Velocidad")
                stat(state.routeETA.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—", "Llegada")
                stat(WidgetStyle.kilometers(state.routeDistanceRemaining), "Restante")
                if !compact {
                    stat(WidgetStyle.transportName(state.transportMode), "Modo")
                }
            }

            HStack(spacing: 8) {
                if state.isPaused == true {
                    IntentCapsule(title: "Reanudar", systemImage: "play.fill", intent: PauseSimulationIntent())
                } else {
                    IntentCapsule(title: "Pausar", systemImage: "pause.fill", intent: PauseSimulationIntent())
                }
                IntentCapsule(title: "Detener", systemImage: "stop.fill", intent: StopSimulationIntent(), tint: .red)
            }
            .foregroundStyle(.white)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.rounded(.subheadline, weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Grande

private struct LargeView: View {
    let entry: StatusEntry
    private var state: SpoofSharedState { entry.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MapImage(image: entry.map)
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            if !state.isActive {
                inactive
            } else if state.mode == .route {
                RouteSummary(entry: entry, compact: false)
            } else {
                fixed
            }
        }
    }

    private var inactive: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recientes").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
            if state.recentPlaces.isEmpty {
                Text("Aún no has simulado ninguna ubicación.")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
            ForEach(state.recentPlaces.prefix(3), id: \.self) { place in
                Link(destination: SpoofWidgetLink.url("point", place: place)) {
                    HStack {
                        Image(systemName: "mappin.circle.fill").foregroundStyle(.white, .gray)
                        Text(place.name).font(.subheadline).lineLimit(1)
                        Spacer()
                        Image(systemName: "play.circle.fill").foregroundStyle(.white.opacity(0.7))
                    }
                    .foregroundStyle(.white)
                    .padding(.vertical, 5)
                }
            }
            Spacer(minLength: 0)
            Link(destination: SpoofWidgetLink.map) {
                Label("Nueva simulación", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(.white.opacity(0.15), in: Capsule())
                    .foregroundStyle(.white)
            }
        }
    }

    private var fixed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.locationName ?? "Ubicación simulada")
                .font(.headline).foregroundStyle(.white).lineLimit(2)
            Text(WidgetStyle.coordinates(state))
                .font(.rounded(.caption, weight: .regular)).foregroundStyle(.white.opacity(0.65))
            HStack {
                stat(WidgetStyle.elapsed(from: state.startTime, to: entry.date), "Tiempo activo")
                stat("\(state.sendCount)", "Envíos")
                stat(state.isConnected ? "Conectado" : "Reconectando", "DVT",
                     color: state.isConnected ? .green : .orange)
            }
            Spacer(minLength: 0)
            IntentCapsule(title: "Detener simulación", systemImage: "stop.fill", intent: StopSimulationIntent(), tint: .red)
                .foregroundStyle(.white)
        }
    }

    private func stat(_ value: String, _ label: String, color: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.rounded(.subheadline, weight: .bold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pantalla de bloqueo

private struct CircularView: View {
    let state: SpoofSharedState

    var body: some View {
        if state.isActive, state.mode == .route {
            Gauge(value: min(max(state.routeProgress ?? 0, 0), 1)) {
                Image(systemName: "mappin")
            } currentValueLabel: {
                Image(systemName: WidgetStyle.transportSymbol(state.transportMode))
            }
            .gaugeStyle(.accessoryCircularCapacity)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "mappin").font(.title2.weight(.semibold))
                    .opacity(state.isActive ? 1 : 0.45)
                if state.isActive {
                    Circle().fill(.green).frame(width: 8, height: 8)
                        .offset(x: 10, y: -10)
                }
            }
        }
    }
}

private struct RectangularView: View {
    let entry: StatusEntry
    private var state: SpoofSharedState { entry.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !state.isActive {
                Text("Spoof · Inactivo").font(.headline)
            } else if state.mode == .route {
                Text("\(WidgetStyle.transportEmoji(state.transportMode)) → \(state.routeDestination ?? "Destino")")
                    .font(.headline).lineLimit(1)
                Text("\(WidgetStyle.kilometers(state.routeDistanceRemaining)) — \(state.routeETA.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")")
                    .font(.rounded(.subheadline))
            } else {
                Text("📍 \(state.locationName ?? "Ubicación simulada")").font(.headline).lineLimit(1)
                Text(WidgetStyle.elapsed(from: state.startTime, to: entry.date)).font(.rounded(.subheadline))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
