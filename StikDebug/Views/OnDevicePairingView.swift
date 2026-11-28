import SwiftUI

struct OnDevicePairingView: View {
    @ObservedObject var service: OnDevicePairingService
    @State private var appleTVPIN = ""
    @State private var pairingAppleTV = false
    @State private var showingAppPlacement = false

    var body: some View {
        Form {
            content
        }
        .navigationTitle("Crear archivo de emparejamiento")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: service.phase)
        .sheet(isPresented: $showingAppPlacement) {
            if let url = service.exportURL {
                PairingFilePlacementView(pairingFileURL: url, target: service.placementTarget)
            }
        }
        .onDisappear {
            service.cancel()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch service.phase {
        case .idle:
            Section {
                Button {
                    pairingAppleTV = false
                    service.start(discoverAppleTVs: false)
                } label: {
                    Label("Emparejar iPhone o iPad", systemImage: "iphone")
                }
                Button {
                    pairingAppleTV = true
                    service.start(advertisePhone: false)
                } label: {
                    Label("Emparejar Apple TV", systemImage: "appletv")
                }
            } footer: {
                Text("Crea un archivo de emparejamiento sin ordenador. El iPhone o iPad que se empareja necesita iOS o iPadOS 27 o posterior. También se puede emparejar un Apple TV.")
            }

        case .discovering:
            if pairingAppleTV {
                Section {
                    if service.appleTVDevices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Buscando Apple TV…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(service.appleTVDevices) { device in
                            Button {
                                appleTVPIN = ""
                                service.pairAppleTV(device)
                            } label: {
                                Label(device.name, systemImage: "appletv")
                            }
                        }
                    }
                } header: {
                    Text("Elige un Apple TV")
                } footer: {
                    Text("En el Apple TV, abre Ajustes › Mandos y dispositivos › App Remote y dispositivos.")
                }
            } else {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Esperando a que se conecte un dispositivo…")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    guideStep(1, "Abre Ajustes en el dispositivo que vas a emparejar.")
                    guideStep(2, "Ve a Privacidad y seguridad › Modo de desarrollador.")
                    guideStep(3, "Toca «Pair with \(service.hostname)».")
                    guideStep(4, "Introduce el código que muestra Spoof o su notificación.")
                } header: {
                    Text("En el iPhone o iPad")
                } footer: {
                    Text("Si es este iPhone, Spoof sigue activa mientras abres Ajustes. Si es otro dispositivo, deja esta pantalla abierta para ver el código.")
                }
            }
            cancelSection

        case .waiting:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(service.mode == .appleTV
                         ? "Pairing with \(service.selectedAppleTVName ?? "Apple TV")…"
                         : "Confirmando el emparejamiento…")
                }
            }
            cancelSection

        case .pin(let pin):
            Section {
                VStack(spacing: 14) {
                    Text(service.mode == .localDevice
                         ? "Introduce este código en Ajustes de este dispositivo"
                         : "Introduce este código en el otro dispositivo")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(pin)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .tracking(6)
                        .textSelection(.enabled)
                    ProgressView()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            cancelSection

        case .appleTVPIN:
            Section {
                TextField("Código de seis dígitos", text: $appleTVPIN)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .onChange(of: appleTVPIN) { _, newValue in
                        appleTVPIN = String(newValue.filter { $0 >= "0" && $0 <= "9" }.prefix(6))
                    }
                Button("Emparejar") {
                    service.submitAppleTVPIN(appleTVPIN)
                    appleTVPIN = ""
                }
                .disabled(appleTVPIN.count != 6)
            } header: {
                Text("Pair with \(service.selectedAppleTVName ?? "Apple TV")")
            } footer: {
                Text("Introduce el código de seis dígitos que muestra tu Apple TV.")
            }
            cancelSection

        case .success(let name, let model, let isLocal):
            Section {
                Label("Emparejamiento completado", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                if !name.isEmpty || !model.isEmpty {
                    Text([name, model].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                if isLocal {
                    Label("Spoof ya lo está usando", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            Section {
                if service.exportURL != nil {
                    Button {
                        showingAppPlacement = true
                    } label: {
                        Label("Colocar en otra app", systemImage: "square.and.arrow.down.on.square")
                    }
                }
                if let exportURL = service.exportURL {
                    ShareLink(item: exportURL) {
                        Label("Exportar archivo de emparejamiento", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text(isLocal
                     ? "El archivo de emparejamiento se ha guardado en Spoof. También puedes colocarlo en otra app compatible o exportarlo."
                     : "Puedes colocar este archivo en una app compatible del dispositivo emparejado o exportarlo.")
            }

        case .failed(let message):
            Section {
                Label("Error de emparejamiento", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Section {
                Button("Reintentar") {
                    service.reset()
                }
            }
        }
    }

    private var cancelSection: some View {
        Section {
            Button("Cancelar", role: .cancel) {
                service.cancel()
            }
        }
    }

    private func guideStep(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(.tint, in: Circle())
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PairingFilePlacementView: View {
    @Environment(\.dismiss) private var dismiss
    let pairingFileURL: URL
    let target: PairingPlacementTarget?
    @State private var apps: [PairingDestinationApp] = []
    @State private var isLoading = true
    @State private var placingApp: PairingDestinationApp?
    @State private var pendingApp: PairingDestinationApp?
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isLoading {
                        ProgressView("Cargando apps instaladas…")
                            .frame(maxWidth: .infinity)
                    } else if apps.isEmpty {
                        Text(target == nil
                             ? "No hay apps compatibles en este dispositivo."
                             : "No hay apps compatibles en el dispositivo emparejado.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(apps) { app in
                            Button {
                                pendingApp = app
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app.name)
                                    Text(app.bundleID)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(placingApp != nil)
                        }
                    }
                } header: {
                    Text("Elige una app")
                } footer: {
                    Text(target == nil
                         ? "LocalDevVPN tiene que estar activado. Solo aparecen apps con una ubicación conocida para el archivo de emparejamiento. La app elegida debe permitir el acceso a su carpeta Documentos."
                         : "Mantén los dos dispositivos en la misma red WiFi. Las apps se leen del dispositivo emparejado. La app elegida debe permitir el acceso a su carpeta Documentos.")
                }
                if let placingApp {
                    Section {
                        ProgressView("Colocando el archivo en \(placingApp.name)…")
                            .frame(maxWidth: .infinity)
                    }
                }
                if let message {
                    Section {
                        Label(message, systemImage: isError ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(isError ? .red : .green)
                    }
                }
            }
            .navigationTitle("Colocar archivo de emparejamiento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hecho") { dismiss() }
                        .disabled(placingApp != nil)
                }
            }
            .confirmationDialog(
                "Replace the pairing file in \(pendingApp?.name ?? "this app")?",
                isPresented: Binding(
                    get: { pendingApp != nil },
                    set: { if !$0 { pendingApp = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingApp
            ) { app in
                Button("Colocar archivo de emparejamiento", role: .destructive) {
                    pendingApp = nil
                    place(in: app)
                }
                Button("Cancelar", role: .cancel) { pendingApp = nil }
            } message: { app in
                Text("Escribe Documents/\(app.path) y sustituye el archivo de emparejamiento que hubiera.")
            }
        }
        .interactiveDismissDisabled(placingApp != nil)
        .task {
            do {
                let loaded = try await Task.detached {
                    try JITEnableContext.shared.pairingDestinationApps(target: target)
                }.value
                guard !Task.isCancelled else { return }
                apps = loaded
            } catch {
                guard !Task.isCancelled else { return }
                isError = true
                message = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func place(in app: PairingDestinationApp) {
        placingApp = app
        message = nil
        Task {
            do {
                let data = try Data(contentsOf: pairingFileURL)
                try await Task.detached {
                    try JITEnableContext.shared.placePairingFile(data, in: app, target: target)
                }.value
                isError = false
                message = "Archivo de emparejamiento colocado en \(app.name)."
            } catch {
                isError = true
                message = error.localizedDescription
            }
            placingApp = nil
        }
    }
}
