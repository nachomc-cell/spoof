//
//  RouteNavigationViews.swift
//  Spoof
//
//  Interfaz de rutas al estilo de Apple Mapas (Fase 2, paso 3):
//    - RoutePlannerCard: "Cómo llegar" (modo de transporte, origen/destino,
//      velocidad personalizada, resumen y botón IR).
//    - RouteNavigationCard: panel inferior durante la ruta (llegada, min, km,
//      velocidad, pausa, ×1/×2/×5, finalizar).
//    - RouteManeuverBanner: aviso superior con la siguiente maniobra.
//

import SwiftUI
import MapKit

/// Una maniobra de MKRoute con la distancia (m) a la que empieza.
struct RouteStepInfo: Equatable {
    let instruction: String
    let startDistance: CLLocationDistance
}

enum RouteFormat {
    static func distance(_ meters: CLLocationDistance) -> String {
        if meters < 1000 {
            let rounded = meters < 100 ? (meters / 10).rounded() * 10 : (meters / 50).rounded() * 50
            return "\(Int(rounded)) m"
        }
        return String(format: meters < 10_000 ? "%.1f km" : "%.0f km", meters / 1000)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func kilometers(_ meters: CLLocationDistance) -> String {
        String(format: meters < 10_000 ? "%.1f" : "%.0f", meters / 1000)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(minutes, seconds > 0 ? 1 : 0)) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }

    /// Icono de flecha según el texto de la maniobra (Mapas en español).
    static func maneuverIcon(_ instruction: String) -> String {
        let text = instruction.lowercased()
        if text.contains("destino") || text.contains("llegar") || text.contains("has llegado") { return "flag.checkered" }
        if text.contains("rotonda") || text.contains("glorieta") { return "arrow.triangle.turn.up.right.circle" }
        if text.contains("media vuelta") || text.contains("cambio de sentido") { return "arrow.uturn.left" }
        if text.contains("ligeramente a la derecha") || text.contains("mantente a la derecha") || text.contains("salida") { return "arrow.up.right" }
        if text.contains("ligeramente a la izquierda") || text.contains("mantente a la izquierda") { return "arrow.up.left" }
        if text.contains("derecha") { return "arrow.turn.up.right" }
        if text.contains("izquierda") { return "arrow.turn.up.left" }
        return "arrow.up"
    }
}

// MARK: - Liquid Glass (iOS 26+, con alternativa de material en versiones anteriores)

extension View {
    /// Fondo de Liquid Glass con la forma dada.
    @ViewBuilder
    func spoofGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// Botón de cristal (o con borde en versiones anteriores).
    @ViewBuilder
    func spoofGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent).tint(tint)
            } else {
                self.buttonStyle(.glass).tint(tint)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent).tint(tint)
            } else {
                self.buttonStyle(.bordered).tint(tint)
            }
        }
    }
}

/// Cápsula de cristal teñido para el modo seleccionado.
private struct SelectedModeGlass: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content.spoofGlass(in: Capsule(), tint: Color.accentColor.opacity(0.35), interactive: true)
        } else {
            content
        }
    }
}

/// Relleno sutil para secciones dentro de una tarjeta de cristal
/// (no se anida cristal dentro de cristal).
private let sectionFill = Color.primary.opacity(0.07)

// MARK: - Cómo llegar

struct RoutePlannerCard: View {
    @Binding var mode: TransportMode
    @Binding var customKmh: Double
    @Binding var customBase: TransportMode
    @Binding var busStops: Bool

    let startTitle: String?
    let endTitle: String?
    let plan: MotionPlan?
    let isLoading: Bool
    let speedLimitStatus: String?
    let canStart: Bool
    let onEdit: () -> Void
    let onClose: () -> Void
    let onGo: () -> Void
    let onSchedule: () -> Void
    let isFavorite: Bool
    let onToggleFavorite: () -> Void

    @State private var customText = ""
    @FocusState private var customFocused: Bool
    /// Plegada: solo una línea con lo esencial, para ver el mapa.
    @State private var collapsed = false

    var body: some View {
        Group {
            if collapsed {
                compactBody
            } else {
                fullBody
            }
        }
        // Deslizar hacia abajo pliega; hacia arriba (o tocar) despliega.
        // Los botones siguen funcionando: un toque no es un deslizamiento.
        .contentShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.height > 50 && !collapsed {
                        customFocused = false
                        withAnimation(.spring(duration: 0.35)) { collapsed = true }
                    } else if value.translation.height < -40 && collapsed {
                        withAnimation(.spring(duration: 0.35)) { collapsed = false }
                    }
                }
        )
    }

    private var grabber: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.5))
            .frame(width: 40, height: 5)
    }

    private var compactBody: some View {
        VStack(spacing: 10) {
            grabber
            HStack(spacing: 12) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    if let plan, !isLoading {
                        Text("\(RouteFormat.duration(plan.duration)) · \(RouteFormat.distance(plan.distance))")
                            .font(.headline)
                        Text("Llegada \(RouteFormat.clock(Date().addingTimeInterval(plan.duration))) · \(endTitle ?? "")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(endTitle ?? "Cómo llegar").font(.headline).lineLimit(1)
                        Text("Calculando ruta…").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .onTapGesture {
            withAnimation(.spring(duration: 0.35)) { collapsed = false }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Toca para ver la ruta completa")
    }

    private var fullBody: some View {
        VStack(spacing: 12) {
            grabber.padding(.top, -6)
            header
            modePicker
            endpoints
            if mode == .custom { customControls }
            if mode == .bus {
                Toggle("Paradas (cada ~400 m, 20 s)", isOn: $busStops)
                    .font(.subheadline)
            }
            resultCard
        }
        .padding(16)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .onAppear { customText = Self.format(customKmh) }
        .onChange(of: customKmh) { _, value in
            if !customFocused { customText = Self.format(value) }
        }
    }

    private var header: some View {
        ZStack {
            Text("Cómo llegar").font(.title3.weight(.bold))
            HStack {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.headline)
                        .foregroundStyle(isFavorite ? .yellow : .primary)
                        .frame(width: 36, height: 36)
                }
                .buttonBorderShape(.circle)
                .spoofGlassButton()
                .disabled(startTitle == nil || endTitle == nil)
                .accessibilityLabel(isFavorite ? "Quitar de favoritos" : "Guardar ruta en favoritos")
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                }
                .buttonBorderShape(.circle)
                .spoofGlassButton()
                .accessibilityLabel("Cerrar ruta")
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(TransportMode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    Image(systemName: item.systemImage)
                        .font(.title3)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Capsule())
                        .modifier(SelectedModeGlass(isSelected: mode == item))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
            }
        }
        .padding(4)
        .spoofGlass(in: Capsule(), interactive: true)
        .animation(.spring(duration: 0.3), value: mode)
    }

    private var endpoints: some View {
        VStack(alignment: .leading, spacing: 0) {
            endpointRow(icon: "location.fill", tint: .blue, title: startTitle ?? "Elige el origen")
            Divider().padding(.leading, 44)
            endpointRow(icon: "mappin.circle.fill", tint: .red, title: endTitle ?? "Elige el destino")
        }
        .background(sectionFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }

    private func endpointRow(icon: String, tint: Color, title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 28)
            Text(title).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    private var customControls: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Velocidad")
                Spacer()
                TextField("50", text: $customText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .focused($customFocused)
                    .onSubmit(applyCustomText)
                    .onChange(of: customFocused) { _, focused in
                        if !focused { applyCustomText() }
                    }
                Text("km/h").foregroundStyle(.secondary)
            }
            Slider(value: $customKmh, in: TransportProfile.customSpeedRangeKmh, step: 1)
            HStack {
                Text("Ruta")
                Spacer()
                Picker("Ruta", selection: $customBase) {
                    Text("A pie").tag(TransportMode.walk)
                    Text("Bici").tag(TransportMode.bike)
                    Text("Coche").tag(TransportMode.car)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
            }
        }
        .font(.subheadline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Aceptar") { customFocused = false }
            }
        }
    }

    private func applyCustomText() {
        let normalized = customText.replacingOccurrences(of: ",", with: ".")
        if let value = Double(normalized) {
            let range = TransportProfile.customSpeedRangeKmh
            customKmh = min(max(value.rounded(), range.lowerBound), range.upperBound)
        }
        customText = Self.format(customKmh)
    }

    private static func format(_ value: Double) -> String { String(Int(value.rounded())) }

    private var resultCard: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                if isLoading || plan == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(startTitle == nil || endTitle == nil ? "Elige origen y destino" : "Calculando ruta…")
                            .foregroundStyle(.secondary)
                    }
                } else if let plan {
                    Text(RouteFormat.duration(plan.duration))
                        .font(.title.weight(.bold))
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Llegada: \(RouteFormat.clock(context.date.addingTimeInterval(plan.duration))) · \(RouteFormat.distance(plan.distance)) · \(Int((plan.averageSpeed * 3.6).rounded())) km/h de media")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let speedLimitStatus {
                        Text(speedLimitStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            Button(action: onSchedule) {
                Image(systemName: "clock")
                    .font(.title3)
                    .frame(width: 32, height: 48)
            }
            .buttonBorderShape(.roundedRectangle(radius: 18))
            .spoofGlassButton()
            .disabled(!canStart)
            .accessibilityLabel("Programar salida")
            Button(action: onGo) {
                Text("IR")
                    .font(.title2.weight(.bold))
                    .frame(width: 64, height: 48)
            }
            .buttonBorderShape(.roundedRectangle(radius: 18))
            .spoofGlassButton(prominent: true, tint: .green)
            .disabled(!canStart)
        }
        .padding(14)
        .background(sectionFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - Navegación

struct RouteNavigationCard: View {
    @ObservedObject var player: RoutePlayer
    let modeTitle: String
    @Binding var follow: Bool
    let onStop: () -> Void
    @State private var collapsed = false

    var body: some View {
        Group {
            if collapsed { compactBody } else { fullBody }
        }
        .contentShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.height > 50 && !collapsed {
                        withAnimation(.spring(duration: 0.35)) { collapsed = true }
                    } else if value.translation.height < -40 && collapsed {
                        withAnimation(.spring(duration: 0.35)) { collapsed = false }
                    }
                }
        )
    }

    private var compactBody: some View {
        VStack(spacing: 10) {
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 40, height: 5)
            HStack(spacing: 12) {
                Image(systemName: player.isPaused ? "pause.circle.fill" : "speedometer")
                    .font(.title3)
                    .foregroundStyle(player.isPaused ? .orange : .primary)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Llegada \(RouteFormat.clock(Date().addingTimeInterval(player.remainingTime))) · \(minutesValue) \(minutesLabel) · \(RouteFormat.kilometers(player.remainingDistance)) km")
                        .font(.headline)
                        .monospacedDigit()
                    Text("\(Int(((player.state?.speed ?? 0) * 3.6).rounded())) km/h · \(modeTitle)\(player.isPaused ? " · en pausa" : "")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up").font(.headline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .onTapGesture { withAnimation(.spring(duration: 0.35)) { collapsed = false } }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Toca para ver los controles de la ruta")
    }

    private var fullBody: some View {
        VStack(spacing: 14) {
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 40, height: 5).padding(.top, -6)
            HStack {
                metric(value: RouteFormat.clock(Date().addingTimeInterval(player.remainingTime)), label: "Llegada")
                metric(value: minutesValue, label: minutesLabel)
                metric(value: RouteFormat.kilometers(player.remainingDistance), label: "km")
            }

            HStack(spacing: 6) {
                Image(systemName: "speedometer")
                Text("\(Int(((player.state?.speed ?? 0) * 3.6).rounded())) km/h · \(modeTitle)")
                if player.state?.isDwelling == true { Text("· en parada") }
                if player.isPaused { Text("· en pausa").foregroundStyle(.orange) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    player.isPaused ? player.resume() : player.pause()
                } label: {
                    Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                        .font(.title3)
                        .frame(width: 44, height: 36)
                }
                .buttonBorderShape(.capsule)
                .spoofGlassButton()
                .accessibilityLabel(player.isPaused ? "Reanudar" : "Pausa")

                Picker("Velocidad de reproducción", selection: Binding(
                    get: { player.multiplier },
                    set: { player.setMultiplier($0) }
                )) {
                    ForEach(RoutePlayer.allowedMultipliers, id: \.self) { value in
                        Text("×\(Int(value))").tag(value)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    follow.toggle()
                } label: {
                    Image(systemName: follow ? "location.north.line.fill" : "location.north.line")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .buttonBorderShape(.circle)
                .spoofGlassButton()
                .accessibilityLabel(follow ? "Dejar de seguir" : "Seguir la ruta")
            }

            Button(role: .destructive, action: onStop) {
                Text("Finalizar ruta")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonBorderShape(.capsule)
            .spoofGlassButton(prominent: true, tint: .red)
        }
        .padding(16)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }

    private var remainingMinutes: Int { Int((player.remainingTime / 60).rounded()) }

    private var minutesValue: String {
        remainingMinutes >= 60 ? "\(remainingMinutes / 60):\(String(format: "%02d", remainingMinutes % 60))" : "\(remainingMinutes)"
    }

    private var minutesLabel: String { remainingMinutes >= 60 ? "h" : "min" }

    private func metric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.headline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct RouteManeuverBanner: View {
    @ObservedObject var player: RoutePlayer
    let steps: [RouteStepInfo]

    var body: some View {
        let distance = player.state?.distance ?? 0
        let upcoming = steps.filter { $0.startDistance > distance + 1 && !$0.instruction.isEmpty }
        HStack(spacing: 16) {
            if let next = upcoming.first {
                Image(systemName: RouteFormat.maneuverIcon(next.instruction))
                    .font(.system(size: 40, weight: .bold))
                    .frame(width: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(RouteFormat.distance(next.startDistance - distance))
                        .font(.system(size: 30, weight: .bold))
                    Text(next.instruction)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Image(systemName: "flag.checkered")
                    .font(.system(size: 36, weight: .bold))
                    .frame(width: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(RouteFormat.distance(player.remainingDistance))
                        .font(.system(size: 30, weight: .bold))
                    Text("Destino").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}

// MARK: - Salida programada

/// Texto que explica al usuario los límites reales de iOS.
enum ScheduledDepartureInfo {
    static let limits = """
    iOS no permite que una app se abra sola a una hora concreta. Para que la ruta arranque sola, Spoof empieza ahora a simular en el origen y se queda esperando en segundo plano hasta la hora de salida.

    • Puedes bloquear el iPhone y usar otras apps.
    • No cierres Spoof desde el selector de apps.
    • Si iOS la cierra (reinicio, falta de memoria…), no podrá arrancar sola: recibirás una notificación para salir a mano.
    """
}

struct ScheduleDepartureSheet: View {
    @Environment(\.dismiss) private var dismiss
    let destinationTitle: String?
    let onConfirm: (Date) -> Void

    @State private var date = Date().addingTimeInterval(15 * 60)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Hora de salida", selection: $date,
                               in: Date().addingTimeInterval(60)...Date().addingTimeInterval(7 * 24 * 3600),
                               displayedComponents: [.date, .hourAndMinute])
                    if let destinationTitle {
                        LabeledContent("Destino", value: destinationTitle)
                    }
                } footer: {
                    Text("Mientras tanto estarás en el origen de la ruta.")
                }

                Section {
                    Label {
                        Text(ScheduledDepartureInfo.limits)
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                    }
                } header: {
                    Text("Cómo funciona")
                }
            }
            .navigationTitle("Programar salida")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Programar") {
                        onConfirm(date)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Aviso superior con la cuenta atrás de la salida programada.
struct ScheduledDepartureBanner: View {
    @ObservedObject var scheduled: ScheduledDeparture
    let onCancel: () -> Void
    let onResume: () -> Void
    let onDepartNow: () -> Void
    @State private var showInfo = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: scheduled.status == .interrupted ? "exclamationmark.triangle.fill" : "clock.fill")
                    .font(.title3)
                    .foregroundStyle(scheduled.status == .interrupted ? .orange : .blue)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(now: context.date)).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                    if showInfo {
                        Text(ScheduledDepartureInfo.limits).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 8) {
                    if scheduled.status == .interrupted {
                        Button(scheduled.isPastDue ? "Salir ahora" : "Reanudar") {
                            scheduled.isPastDue ? onDepartNow() : onResume()
                        }
                        .font(.caption.weight(.semibold))
                    }
                    Button("Cancelar", action: onCancel)
                        .font(.caption)
                    Button {
                        withAnimation { showInfo.toggle() }
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("Cómo funciona la salida programada")
                }
            }
        }
    }

    private func title(now: Date) -> String {
        guard let trip = scheduled.trip else { return "" }
        let clock = RouteFormat.clock(trip.date)
        switch scheduled.status {
        case .interrupted:
            return scheduled.isPastDue
                ? "La salida de las \(clock) no pudo arrancar"
                : "Salida de las \(clock) en pausa"
        default:
            let remaining = trip.date.timeIntervalSince(now)
            if remaining <= 0 { return "Saliendo…" }
            return "Salida a las \(clock) · en \(Self.countdown(remaining))"
        }
    }

    private var detail: String {
        guard let trip = scheduled.trip else { return "" }
        switch scheduled.status {
        case .interrupted:
            return "Spoof se cerró y no podía esperar. Destino: \(trip.end.title)."
        default:
            return "Esperando en el origen hacia \(trip.end.title). No cierres Spoof."
        }
    }

    private static func countdown(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        if s >= 3600 { return "\(s / 3600) h \((s % 3600) / 60) min" }
        if s >= 60 { return "\(s / 60) min \(s % 60) s" }
        return "\(s) s"
    }
}

/// Pantalla de espera de una salida programada: ocupa el panel inferior como
/// la navegación y explica qué está pasando y qué no hacer.
struct ScheduledWaitingCard: View {
    @ObservedObject var scheduled: ScheduledDeparture
    let plan: MotionPlan?
    let modeTitle: String
    let onDepartNow: () -> Void
    let onCancel: () -> Void
    @State private var confirmCancel = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.checkmark.fill")
                        .foregroundStyle(.blue)
                    Text("Salida programada")
                        .font(.headline)
                }

                if let trip = scheduled.trip {
                    HStack {
                        metric(value: countdown(trip.date.timeIntervalSince(context.date)), label: "para salir")
                        metric(value: RouteFormat.clock(trip.date), label: "Salida")
                        metric(value: plan.map { RouteFormat.clock(trip.date.addingTimeInterval($0.duration)) } ?? "–",
                               label: "Llegada")
                    }

                    Text("\(trip.start.title) → \(trip.end.title)\(plan.map { " · \(RouteFormat.distance($0.distance))" } ?? "") · \(modeTitle)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }

                VStack(alignment: .leading, spacing: 8) {
                    explanation("location.fill", "Ya estás en el origen. La ruta empezará sola a la hora de salida.")
                    explanation("lock.iphone", "Puedes bloquear el iPhone o usar otras apps mientras esperas.")
                    explanation("xmark.app", "No cierres Spoof desde el selector de apps: iOS no permite que se vuelva a abrir sola.")
                    explanation("bell.badge", "Si iOS la cierra (reinicio, falta de memoria…), recibirás una notificación para salir a mano.")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                HStack(spacing: 10) {
                    Button { confirmCancel = true } label: {
                        Text("Cancelar salida")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonBorderShape(.capsule)
                    .spoofGlassButton(tint: .red)

                    Button(action: onDepartNow) {
                        Text("Salir ahora")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonBorderShape(.capsule)
                    .spoofGlassButton(prominent: true, tint: .green)
                    .disabled(plan == nil)
                }
            }
        }
        .padding(16)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .confirmationDialog("¿Cancelar la salida programada?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancelar salida", role: .destructive, action: onCancel)
            Button("Seguir esperando", role: .cancel) {}
        } message: {
            Text("Seguirás en el origen hasta que detengas la simulación.")
        }
    }

    private func metric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func explanation(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text).font(.footnote)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
    }

    private func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        if s >= 3600 { return "\(s / 3600):\(String(format: "%02d", (s % 3600) / 60))h" }
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }
}

// MARK: - Punto (lugar)

/// Panel inferior con el punto elegido: nombre, coordenadas, favorito y simular.
struct PlaceCard: View {
    let title: String
    let coordinate: CLLocationCoordinate2D
    let isFavorite: Bool
    let canSimulate: Bool
    let canStop: Bool
    let onToggleFavorite: () -> Void
    let onStop: () -> Void
    let onSimulate: () -> Void
    let onClose: () -> Void
    /// Con la simulación activa no se puede cerrar la tarjeta (hay que
    /// poder pulsar Detener); la X vuelve al detenerla.
    var showsClose = true

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.headline)
                        .foregroundStyle(isFavorite ? .yellow : .primary)
                        .frame(width: 36, height: 36)
                }
                .buttonBorderShape(.circle)
                .spoofGlassButton()
                .accessibilityLabel(isFavorite ? "Quitar de favoritos" : "Guardar lugar en favoritos")

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showsClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .frame(width: 36, height: 36)
                    }
                    .buttonBorderShape(.circle)
                    .spoofGlassButton()
                    .accessibilityLabel("Cerrar")
                }
            }

            HStack(spacing: 10) {
                Button(action: onStop) {
                    Text("Detener").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonBorderShape(.capsule)
                .spoofGlassButton(tint: .red)
                .disabled(!canStop)

                Button(action: onSimulate) {
                    Text("Simular ubicación").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonBorderShape(.capsule)
                .spoofGlassButton(prominent: true, tint: .blue)
                .disabled(!canSimulate)
            }
        }
        .padding(16)
        .spoofGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}
