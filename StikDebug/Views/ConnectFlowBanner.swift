//
//  ConnectFlowBanner.swift
//  Spoof
//
//  Aviso superior del mapa mientras dura el flujo "elegir y luego conectar".
//

import SwiftUI

struct ConnectFlowBanner: View {
    @ObservedObject var flow: ConnectFlow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
                .font(.title3)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch flow.phase {
            case .waitingAirplaneOn, .connecting:
                Button("Cancelar") { flow.cancel() }
                    .font(.caption.weight(.semibold))
            case .waitingAirplaneOff, .finished, .failed:
                Button("OK") { flow.dismiss() }
                    .font(.caption.weight(.semibold))
            case .idle:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch flow.phase {
        case .connecting:
            ProgressView()
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        default:
            Image(systemName: "airplane").foregroundStyle(.orange)
        }
    }

    private var title: String {
        switch flow.phase {
        case .idle: return ""
        case .waitingAirplaneOn:
            if flow.useShortcuts { return "Activando el modo avión…" }
            return flow.pendingIsRoute ? "Activa el modo avión para iniciar la simulación de ruta" : "Activa el modo avión"
        case .connecting: return "Conectando…"
        case .waitingAirplaneOff:
            return flow.useShortcuts ? "Desactivando el modo avión…" : "Ya puedes desactivar el modo avión"
        case .finished(let message): return message
        case .failed(let message): return message
        }
    }

    private var detail: String? {
        switch flow.phase {
        case .waitingAirplaneOn where !flow.useShortcuts:
            if flow.pendingIsRoute {
                return "Desliza desde la esquina superior derecha y toca el avión. Spoof conectará sola e iniciará la ruta. Deja LocalDevVPN activado."
            }
            return flow.isRepair
                ? "Desliza desde la esquina superior derecha y toca el avión. Spoof reconectará sola en cuanto lo detecte. Deja LocalDevVPN activado."
                : "Desliza desde la esquina superior derecha y toca el avión. Spoof conectará sola y enviará el punto elegido. Deja LocalDevVPN activado."
        case .waitingAirplaneOn:
            return "Se está ejecutando el Atajo «\(flow.onShortcutName)»."
        case .connecting:
            if flow.pendingIsRoute { return "Abriendo el túnel e iniciando la ruta." }
            return flow.isRepair ? "Reconectando la simulación." : "Abriendo el túnel y enviando el punto elegido."
        case .waitingAirplaneOff where !flow.useShortcuts:
            return "La simulación ya está activa y seguirá con datos móviles."
        case .waitingAirplaneOff:
            return "Se está ejecutando el Atajo «\(flow.offShortcutName)»."
        default:
            return nil
        }
    }
}

/// Aviso superior de la reconexión automática (SimulationHealth).
struct SimulationHealthBanner: View {
    @ObservedObject var health: SimulationHealth
    @ObservedObject var flow: ConnectFlow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch health.state {
        case .recovered:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .lost:
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.red)
        default:
            ProgressView()
        }
    }

    private var title: String {
        switch health.state {
        case .healthy: return ""
        case .recovered: return "Conexión recuperada"
        case .reconnecting(_, let attempts): return "Reconectando… (intento \(attempts))"
        case .lost: return "Sin conexión con la simulación"
        }
    }

    private var detail: String? {
        switch health.state {
        case .reconnecting:
            return "La simulación sigue en marcha; Spoof reintenta sola."
        case .lost(let since, _):
            let minutes = max(1, Int(Date().timeIntervalSince(since) / 60))
            return flow.isCellularOnly
                ? "Con solo datos móviles hace falta el modo avión unos segundos (\(minutes) min sin conexión)."
                : "Comprueba que LocalDevVPN está conectado. Spoof sigue reintentando."
        default:
            return nil
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch health.state {
        case .lost where flow.isCellularOnly:
            Button("Modo avión") { flow.beginRepair() }
                .font(.caption.weight(.semibold))
        case .reconnecting, .lost:
            Button("Reintentar") { health.retryNow() }
                .font(.caption.weight(.semibold))
        default:
            EmptyView()
        }
    }
}
