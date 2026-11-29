//
//  SpoofLiveActivity.swift
//  SpoofWidget
//
//  Live Activity de la simulación: pantalla de bloqueo / banner e Isla
//  Dinámica (compacta, mínima y expandida).
//
//  Los contadores (tiempo activo, tiempo restante) usan Text(timerInterval:)
//  y avanzan solos sin que la app tenga que actualizar cada segundo.
//
//  Nota: las Live Activities no reproducen animaciones continuas
//  (repeatForever); el "pulso" del punto es un aro estático.
//

import ActivityKit
import SwiftUI
import WidgetKit

struct SpoofLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpoofActivityAttributes.self) { context in
            LockScreenActivityView(state: context.state)
                .activityBackgroundTint(context.state.mode == .route
                                        ? Color(red: 0.06, green: 0.12, blue: 0.30).opacity(0.85)
                                        : Color(red: 0.04, green: 0.22, blue: 0.14).opacity(0.85))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.state.mode == .route ? SpoofWidgetLink.route : SpoofWidgetLink.map)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                // El builder de la isla no admite if: cada región decide su contenido.
                DynamicIslandExpandedRegion(.leading) {
                    if state.mode == .route {
                        Image(systemName: WidgetStyle.transportSymbol(state.transportMode))
                            .font(.title3).foregroundStyle(.cyan)
                    } else {
                        PulsingPin(size: 44, color: .green)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.mode == .route {
                        Text("\(Int(((state.progress ?? 0) * 100).rounded()))%")
                            .font(.rounded(.title3, weight: .bold))
                    } else {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(timerInterval: state.startDate...Date.distantFuture, countsDown: false)
                                .font(.rounded(.headline)).monospacedDigit()
                                .multilineTextAlignment(.trailing)
                            Text("activo").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 90)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    if state.mode == .route {
                        Text("\(state.routeOrigin ?? "Origen") → \(state.routeDestination ?? "Destino")")
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                    } else {
                        VStack(spacing: 2) {
                            Text("Simulación activa").font(.subheadline.weight(.semibold))
                            Text(state.locationName).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if state.mode == .route {
                        VStack(spacing: 8) {
                            ProgressBar(value: state.progress ?? 0, color: .cyan, height: 6)
                            RouteStatsRow(state: state)
                        }
                    }
                }
            } compactLeading: {
                Image("SpoofLogo")
                    .resizable().scaledToFit().frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } compactTrailing: {
                if state.mode == .route {
                    HStack(spacing: 2) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                        Text("\(Int((state.speedKmh ?? 0).rounded()))")
                            .font(.rounded(.caption, weight: .bold)).monospacedDigit()
                    }
                    .foregroundStyle(.cyan)
                } else {
                    ZStack {
                        Circle().stroke(.green.opacity(0.5), lineWidth: 1.5).frame(width: 20, height: 20)
                        Text("📍").font(.caption2)
                    }
                }
            } minimal: {
                if state.mode == .route {
                    Gauge(value: min(max(state.progress ?? 0, 0), 1)) {
                        EmptyView()
                    } currentValueLabel: {
                        Image(systemName: WidgetStyle.transportSymbol(state.transportMode)).font(.caption2)
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(.cyan)
                } else {
                    Image(systemName: "mappin.circle.fill").foregroundStyle(.white, .green)
                }
            }
            .widgetURL(state.mode == .route ? SpoofWidgetLink.route : SpoofWidgetLink.map)
            .keylineTint(state.mode == .route ? .cyan : .green)
        }
    }
}

// MARK: - Pantalla de bloqueo / banner

private struct LockScreenActivityView: View {
    let state: SpoofActivityAttributes.ContentState

    var body: some View {
        Group {
            if state.mode == .route {
                route
            } else {
                fixed
            }
        }
        .padding(16)
        .foregroundStyle(.white)
    }

    private var fixed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Simulación activa", systemImage: "mappin.circle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.green)
            Text(state.locationName)
                .font(.title3.weight(.semibold)).lineLimit(2)
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                    Text(timerInterval: state.startDate...Date.distantFuture, countsDown: false)
                        .monospacedDigit()
                }
                .font(.rounded(.subheadline))
                Spacer()
                ConnectionBadge(isConnected: state.isConnected)
            }
        }
    }

    private var route: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(state.isPaused == true ? "Ruta en pausa" : "Ruta",
                      systemImage: WidgetStyle.transportSymbol(state.transportMode))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state.isPaused == true ? .yellow : .cyan)
                Spacer()
                if !state.isConnected { ConnectionBadge(isConnected: false) }
            }
            Text("\(state.routeOrigin ?? "Origen") → \(state.routeDestination ?? "Destino")")
                .font(.headline).lineLimit(1)
            HStack(spacing: 8) {
                ProgressBar(value: state.progress ?? 0, color: .cyan, height: 7)
                Text("\(Int(((state.progress ?? 0) * 100).rounded()))%")
                    .font(.rounded(.caption, weight: .bold)).monospacedDigit()
            }
            RouteStatsRow(state: state)
        }
    }
}

/// velocidad | tiempo restante | distancia restante
private struct RouteStatsRow: View {
    let state: SpoofActivityAttributes.ContentState

    var body: some View {
        HStack {
            Label(WidgetStyle.speed(state.speedKmh), systemImage: "gauge.with.dots.needle.33percent")
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let eta = state.etaDate, eta > Date(), state.isPaused != true {
                    Label {
                        Text(timerInterval: Date()...eta, countsDown: true).monospacedDigit()
                    } icon: {
                        Image(systemName: "timer")
                    }
                } else {
                    Label("—", systemImage: "timer")
                }
            }
            .frame(maxWidth: .infinity)
            Label(WidgetStyle.kilometers(state.distanceRemainingKm), systemImage: "mappin.and.ellipse")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.rounded(.caption))
        .lineLimit(1)
    }
}

private struct ConnectionBadge: View {
    let isConnected: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(isConnected ? .green : .orange).frame(width: 8, height: 8)
            Text(isConnected ? "Conectado" : "Reconectando")
        }
        .font(.caption.weight(.medium))
    }
}
