//
//  StatusSection.swift
//  Spoof
//
//  Ajustes ▸ Estado (Fase 2, punto 11): todo el estado de un vistazo.
//

import SwiftUI

struct StatusSection: View {
    @ObservedObject private var tunnel = TunnelManager.shared
    @ObservedObject private var session = LocationSimulationSession.shared
    @ObservedObject private var player = RoutePlayer.shared
    @ObservedObject private var health = SimulationHealth.shared
    @ObservedObject private var flow = ConnectFlow.shared
    @ObservedObject private var ddi = MountingProgress.shared
    @ObservedObject private var scheduled = ScheduledDeparture.shared
    @State private var signing = SigningInfo.current()

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Group {
                    row("Firma", signingValue, signingLevel, icon: "signature")
                    row("Red", flow.networkLabel, flow.isCellularOnly ? .warning : .ok, icon: "antenna.radiowaves.left.and.right")
                    row("LocalDevVPN", vpnUp ? "Activo" : "Desconectado", vpnUp ? .ok : .error, icon: "network")
                    row("Túnel", tunnelValue, tunnelLevel, icon: "point.3.connected.trianglepath.dotted")
                    row("Simulación", simulationValue, session.isActive ? .ok : .neutral, icon: "location.fill")
                    row("Reconexión", healthValue, healthLevel, icon: "arrow.triangle.2.circlepath")
                    row("DDI", ddi.coolisMounted ? "Montada" : "No montada", ddi.coolisMounted ? .ok : .warning, icon: "externaldrive.fill")
                    row("Emparejamiento", pairingPresent ? "Archivo presente" : "Falta el archivo", pairingPresent ? .ok : .error, icon: "lock.shield")
                    row("Atajos modo avión", flow.useShortcuts ? "\(flow.onShortcutName) / \(flow.offShortcutName)" : "Desactivados", .neutral, icon: "airplane")
                    if scheduled.trip != nil {
                        row("Salida programada", scheduleValue, scheduled.status == .interrupted ? .warning : .ok, icon: "clock")
                    }
                }
            }
            NavigationLink {
                DiagnosticLogView()
            } label: {
                Label("Registro de diagnóstico", systemImage: "waveform.path.ecg")
            }
        } header: {
            Text("Estado")
        } footer: {
            if let signing, signing.daysLeft < 2 {
                Text("La firma caduca pronto: renueva Spoof en SideStore para que no deje de abrirse.")
                    .foregroundStyle(.orange)
            } else if let signing, SigningReminder.daysSinceRefresh(signing) >= Double(SigningReminder.firstReminderDay) {
                Text("Hace \(Int(SigningReminder.daysSinceRefresh(signing))) días que no se renueva. Renueva tus apps en SideStore (con WiFi).")
                    .foregroundStyle(.orange)
            }
        }
        .onAppear { signing = SigningInfo.current() }
    }

    // MARK: - Valores

    private enum Level { case ok, warning, error, neutral }

    private var vpnUp: Bool { ConnectionDiagnostics.isTunnelInterfaceUp() }

    private var pairingPresent: Bool {
        FileManager.default.fileExists(atPath: PairingFileStore.url.path)
    }

    private var signingValue: String {
        guard let signing else { return "Desconocida" }
        let date = signing.expirationDate.formatted(date: .abbreviated, time: .shortened)
        let days = signing.daysLeft
        if days <= 0 { return "Caducada (\(date))" }
        if days < 1 { return "Caduca hoy · \(date)" }
        return "\(Int(days)) días · \(date)"
    }

    private var signingLevel: Level {
        guard let signing else { return .neutral }
        if signing.daysLeft <= 0 { return .error }
        return signing.daysLeft < 2 ? .warning : .ok
    }

    private var tunnelValue: String {
        if tunnel.isConnected { return "Conectado" }
        if tunnel.isStarting { return "Conectando…" }
        if session.isActive { return "Sin túnel general (la simulación usa el suyo)" }
        return "Sin conectar"
    }

    private var tunnelLevel: Level {
        if tunnel.isConnected || session.isActive { return .ok }
        return tunnel.isStarting ? .neutral : .warning
    }

    private var simulationValue: String {
        guard session.isActive else { return "Inactiva" }
        if player.isActive { return player.isPaused ? "Ruta en pausa" : "Ruta en marcha" }
        if let c = session.coordinate {
            return String(format: "Punto %.4f, %.4f", c.latitude, c.longitude)
        }
        return "Activa"
    }

    private var healthValue: String {
        switch health.state {
        case .healthy: return "Correcta"
        case .recovered: return "Recuperada"
        case .reconnecting(_, let attempts): return "Reconectando (intento \(attempts))"
        case .lost: return "Conexión perdida"
        }
    }

    private var healthLevel: Level {
        switch health.state {
        case .healthy, .recovered: return .ok
        case .reconnecting: return .warning
        case .lost: return .error
        }
    }

    private var scheduleValue: String {
        guard let trip = scheduled.trip else { return "" }
        let time = trip.date.formatted(date: .omitted, time: .shortened)
        return scheduled.status == .interrupted ? "Interrumpida (\(time))" : "A las \(time) → \(trip.end.title)"
    }

    // MARK: - Fila

    private func row(_ title: String, _ value: String, _ level: Level, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
            Circle().fill(color(level)).frame(width: 8, height: 8)
        }
        .font(.subheadline)
    }

    private func color(_ level: Level) -> Color {
        switch level {
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        case .neutral: return .gray
        }
    }
}
