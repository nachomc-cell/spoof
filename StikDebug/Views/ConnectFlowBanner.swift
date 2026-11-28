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
            return flow.useShortcuts ? "Activando el modo avión…" : "Activa el modo avión"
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
            return "Desliza desde la esquina superior derecha y toca el avión. Spoof conectará sola y enviará el punto elegido. Deja LocalDevVPN activado."
        case .waitingAirplaneOn:
            return "Se está ejecutando el Atajo «\(flow.onShortcutName)»."
        case .connecting:
            return "Abriendo el túnel y enviando el punto elegido."
        case .waitingAirplaneOff where !flow.useShortcuts:
            return "La simulación ya está activa y seguirá con datos móviles."
        case .waitingAirplaneOff:
            return "Se está ejecutando el Atajo «\(flow.offShortcutName)»."
        default:
            return nil
        }
    }
}
