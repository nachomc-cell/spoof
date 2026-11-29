//  SettingsView.swift
//  StikDebug
//
//  Created by Stephen on 3/27/25.

import SwiftUI
import UIKit

private enum SettingsLinks {
    static let githubStars = URL(string: "https://github.com/StikDebug/StikDebug")!
    static let pairingFileGuide = URL(string: "https://github.com/StikDebug/StikDebug/blob/main/PAIRING.md")!
    static let discord = URL(string: "https://discord.gg/qahjXNTDwS")!
}

struct SettingsView: View {
    @StateObject private var onDevicePairing = OnDevicePairingService.shared
    @ObservedObject private var notifications = NotificationManager.shared
    @State private var showRequiredShortcuts = false
    @AppStorage(ConnectFlow.Keys.useShortcuts) private var useAirplaneShortcuts = false
    @AppStorage(VPNWatchdog.Keys.enabled) private var vpnWatchdogEnabled = true
    @AppStorage(VPNWatchdog.Keys.shortcutName) private var vpnShortcutName = ""
    @AppStorage(ConnectFlow.Keys.onShortcutName) private var airplaneOnShortcutName = ""
    @AppStorage(ConnectFlow.Keys.offShortcutName) private var airplaneOffShortcutName = ""
    @AppStorage(UserDefaults.Keys.txmOverride) private var overrideTXMDetection = false
    @AppStorage(UserDefaults.Keys.confirmExternalJITRequests) private var confirmExternalJITRequests = true
    @AppStorage("keepAliveAudio") private var keepAliveAudio = true
    @AppStorage("keepAliveLocation") private var keepAliveLocation = true
    @AppStorage(UserDefaults.Keys.targetDeviceIP) private var targetDeviceIP = DeviceConnectionContext.defaultTargetIPAddress
    @AppStorage("TunnelRemotePairingPort") private var remotePairingPortOverride = ""
    @AppStorage(UserDefaults.Keys.mallocDebug) private var mallocDebug = false

    private enum ConnectionField: Hashable {
        case address
        case port
    }

    @FocusState private var focusedConnectionField: ConnectionField?
    @State private var targetDeviceIPInput = ""
    @State private var remotePairingPortInput = ""
    @State private var automaticPortPlaceholder = "Buscando…"
    @State private var isShowingPairingFilePicker = false
    @State private var isImportingFile = false
    @State private var pairingImportMessage: (text: String, isError: Bool)?
    @State private var showDDIConfirmation = false
    @State private var isRedownloadingDDI = false
    @State private var ddiDownloadProgress: Double = 0.0
    @State private var ddiStatusMessage: String = ""
    @State private var ddiResultMessage: (text: String, isError: Bool)?

    private var appVersion: String {
        let marketingVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return marketingVersion
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 12) {
                            Image("Spoof")
                                .resizable().aspectRatio(contentMode: .fit)
                                .frame(width: 80, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            Text("Spoof").font(.title2.weight(.semibold))
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .padding(.vertical, 8)
                }

                StatusSection()

                if notifications.authorization == .denied {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Notificaciones desactivadas").font(.subheadline.weight(.semibold))
                                Text("Spoof no podrá avisarte de que la simulación sigue activa, de una conexión perdida ni de la renovación. Actívalas en Ajustes de iOS ▸ Apps ▸ Spoof ▸ Notificaciones ▸ Permitir notificaciones.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "bell.slash.fill").foregroundStyle(.orange)
                        }
                        Button("Abrir Ajustes de iOS") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }

                Section("Emparejamiento") {
                    NavigationLink {
                        OnDevicePairingView(service: onDevicePairing)
                    } label: {
                        Label("Emparejar un dispositivo", systemImage: "iphone.and.arrow.forward")
                    }

                    Button {
                        isShowingPairingFilePicker = true
                    } label: {
                        Label("Importar archivo de emparejamiento", systemImage: "doc.badge.plus")
                    }
                    .disabled(isImportingFile)

                    if isImportingFile {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Importando archivo de emparejamiento…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let pairingImportMessage {
                        Label(
                            pairingImportMessage.text,
                            systemImage: pairingImportMessage.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(pairingImportMessage.isError ? .red : .green)
                    }
                }

                Section {
                    Toggle(isOn: $keepAliveAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Audio silencioso")
                            Text("Reproduce audio inaudible para que iOS mantenga la app activa.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: keepAliveAudio) { _, enabled in
                        handleAudioKeepAliveChange(enabled)
                    }

                    Toggle(isOn: $keepAliveLocation) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ubicación en segundo plano")
                            Text("Usa ubicación de baja precisión para seguir activa cuando hace falta.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: keepAliveLocation) { _, enabled in
                        handleLocationKeepAliveChange(enabled)
                    }

                } header: {
                    Text("Mantener activa en segundo plano")
                }

                Section {
                    Toggle(isOn: $vpnWatchdogEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Reactivar automáticamente")
                            Text("Si LocalDevVPN está desactivado al abrir Spoof o se desactiva mientras la usas, ejecuta el Atajo al instante.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if vpnWatchdogEnabled {
                        HStack {
                            Text("Atajo")
                            Spacer()
                            TextField(VPNWatchdog.defaultShortcutName, text: $vpnShortcutName)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }
                } header: {
                    Text("LocalDevVPN")
                } footer: {
                    Text("Crea en Atajos un atajo llamado así con la acción de LocalDevVPN que la conecta. Con Spoof en segundo plano iOS no deja abrir Atajos: recibirás una notificación y, al tocarla, se ejecuta.")
                }

                Section {
                    Toggle(isOn: $useAirplaneShortcuts) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Usar Atajos")
                            Text("Activa y desactiva el modo avión solo cuando hay que conectar con datos móviles.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if useAirplaneShortcuts {
                        HStack {
                            Text("Activar")
                            Spacer()
                            TextField(ConnectFlow.defaultOnShortcutName, text: $airplaneOnShortcutName)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                        HStack {
                            Text("Desactivar")
                            Spacer()
                            TextField(ConnectFlow.defaultOffShortcutName, text: $airplaneOffShortcutName)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                    }
                } header: {
                    Text("Modo avión automático")
                } footer: {
                    Text("Crea en la app Atajos dos atajos con la acción de modo avión: uno que lo active y otro que lo desactive, con los nombres de arriba. Sin Atajos, Spoof te pedirá que lo actives a mano y conectará sola en cuanto lo detecte.")
                }

                Section("Avanzado") {
                    HStack {
                        Text("IP del dispositivo")
                        Spacer()
                        TextField(DeviceConnectionContext.defaultTargetIPAddress, text: $targetDeviceIPInput)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .keyboardType(.decimalPad)
                            .focused($focusedConnectionField, equals: .address)
                            .frame(maxWidth: 160)
                    }
                    HStack {
                        Text("Puerto de Remote Pairing")
                        Spacer()
                        TextField(automaticPortPlaceholder, text: $remotePairingPortInput)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                            .keyboardType(.numberPad)
                            .focused($focusedConnectionField, equals: .port)
                            .frame(maxWidth: 160)
                    }
                    Button { openAppFolder() } label: {
                        Label("Carpeta de la app", systemImage: "folder")
                    }.foregroundStyle(.primary)
                    Button { showDDIConfirmation = true } label: {
                        Label("Volver a descargar la DDI", systemImage: "arrow.down.circle")
                    }.foregroundStyle(.primary).disabled(isRedownloadingDDI)
                    if isRedownloadingDDI {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: ddiDownloadProgress, total: 1.0)
                            Text(ddiStatusMessage).font(.caption).foregroundStyle(.secondary)
                        }
                    } else if let result = ddiResultMessage {
                        Text(result.text).font(.caption).foregroundStyle(result.isError ? .red : .green)
                    }
                }

                Section("Ayuda") {
                    Button {
                        UserDefaults.standard.set(false, forKey: OnboardingKeys.hasSeenOnboarding)
                    } label: {
                        Label("Ver tutorial otra vez", systemImage: "book.pages")
                    }
                    Button {
                        showRequiredShortcuts = true
                    } label: {
                        Label("Configurar atajos necesarios", systemImage: "square.2.layers.3d")
                    }
                    Button(action: connectLocalDevVPN) {
                        Label("Conectar LocalDevVPN", systemImage: "network")
                    }
                }

                Section {
                    Text(versionFooter)
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Ajustes")
            .background(KeyboardTapDismissal())
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showRequiredShortcuts) {
            RequiredShortcutsSheet()
        }
        .onAppear {
            notifications.refreshAuthorization()
            targetDeviceIPInput = targetDeviceIP
            remotePairingPortInput = remotePairingPortOverride
        }
        .task(id: targetDeviceIP) {
            automaticPortPlaceholder = "Buscando…"
            let result = await Task.detached {
                RemotePairingPortResolver.discover()
            }.value
            guard !Task.isCancelled else { return }
            automaticPortPlaceholder = result.source == "Bonjour"
                ? "Bonjour (\(result.port))"
                : "Por defecto (\(result.port))"
        }
        .onChange(of: focusedConnectionField) { _, field in
            if field == nil {
                applyConnectionSettings()
            }
        }
        .onDisappear {
            applyConnectionSettings()
        }
        .fileImporter(
            isPresented: $isShowingPairingFilePicker,
            allowedContentTypes: PairingFileStore.supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }

                let fileManager = FileManager.default
                isImportingFile = true
                pairingImportMessage = nil

                do {
                    try PairingFileStore.importFromPicker(url, fileManager: fileManager)
                    isImportingFile = false
                    pairingImportMessage = (String(localized: "Importado correctamente"), false)
                    startTunnelInBackground()
                    schedulePairingStatusDismiss()
                } catch {
                    isImportingFile = false
                    pairingImportMessage = (String(localized: "Error al importar: \(error.localizedDescription)"), true)
                    schedulePairingStatusDismiss()
                }
            case .failure(let error):
                isImportingFile = false
                pairingImportMessage = (String(localized: "Error al importar: \(error.localizedDescription)"), true)
                schedulePairingStatusDismiss()
            }
        }
        .confirmationDialog("¿Volver a descargar la DDI?", isPresented: $showDDIConfirmation, titleVisibility: .visible) {
            Button("Descargar", role: .destructive) {
                redownloadDDIPressed()
            }
            Button("Cancelar", role: .cancel) { }
        } message: {
            Text("Se borrarán los archivos actuales de la DDI antes de descargarlos de nuevo.")
        }
    }

    private func applyConnectionSettings() {
        let address = targetDeviceIPInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = remotePairingPortInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address != targetDeviceIP || port != remotePairingPortOverride else { return }
        targetDeviceIP = address
        remotePairingPortOverride = port
        TunnelManager.shared.restart()
    }

    private var versionFooter: String {
        "Spoof \(appVersion) • iOS \(UIDevice.current.systemVersion)"
    }

    private func handleAudioKeepAliveChange(_ enabled: Bool) {
        if !enabled, !keepAliveLocation {
            keepAliveLocation = true
            BackgroundLocationManager.shared.requestAuthorizationIfNeeded()
        }
        BackgroundAudioManager.shared.configurationDidChange()
        BackgroundLocationManager.shared.configurationDidChange()
    }

    private func handleLocationKeepAliveChange(_ enabled: Bool) {
        if enabled {
            BackgroundLocationManager.shared.requestAuthorizationIfNeeded()
        } else if !keepAliveAudio {
            keepAliveAudio = true
        }
        BackgroundAudioManager.shared.configurationDidChange()
        BackgroundLocationManager.shared.configurationDidChange()
    }

    // MARK: - Business Logic

    private func openAppFolder() {
        guard let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let path = documentsURL.absoluteString.replacingOccurrences(of: "file://", with: "shareddocuments://")
        if let url = URL(string: path) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    private func redownloadDDIPressed() {
        guard !isRedownloadingDDI else { return }
        Task {
            await MainActor.run {
                isRedownloadingDDI = true
                ddiDownloadProgress = 0
                ddiStatusMessage = String(localized: "Preparando la descarga…")
                ddiResultMessage = nil
            }
            do {
                try await redownloadDDI { progress, status in
                    Task { @MainActor in
                        self.ddiDownloadProgress = progress
                        self.ddiStatusMessage = status
                    }
                }
                await MainActor.run {
                    isRedownloadingDDI = false
                    ddiResultMessage = (String(localized: "DDI descargada de nuevo correctamente."), false)
                }
            } catch {
                await MainActor.run {
                    isRedownloadingDDI = false
                    ddiResultMessage = (String(localized: "No se pudo descargar la DDI: \(error.localizedDescription)"), true)
                }
            }
        }
        scheduleDDIStatusDismiss()
    }

    private func schedulePairingStatusDismiss() {
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await MainActor.run {
                if !isImportingFile {
                    pairingImportMessage = nil
                }
            }
        }
    }

    private func scheduleDDIStatusDismiss() {
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await MainActor.run {
                if !isRedownloadingDDI {
                    ddiResultMessage = nil
                }
            }
        }
    }
}

private struct KeyboardTapDismissal: UIViewRepresentable {
    func makeUIView(context: Context) -> DismissalView {
        DismissalView()
    }

    func updateUIView(_ uiView: DismissalView, context: Context) {}

    final class DismissalView: UIView, UIGestureRecognizerDelegate {
        private weak var attachedWindow: UIWindow?
        private lazy var tapRecognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachedWindow?.removeGestureRecognizer(tapRecognizer)
            attachedWindow = window
            window?.addGestureRecognizer(tapRecognizer)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UIInputView {
                    return false
                }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc private func dismissKeyboard() {
            window?.endEditing(true)
        }
    }
}

func connectLocalDevVPN() {
    let callbackScheme = ProcessInfo.processInfo.environment["LC_HOME_PATH"] != nil
        ? "livecontainer"
        : ConnectFlow.urlScheme
    guard let url = URL(string: "localdevvpn://enable?scheme=\(callbackScheme)") else { return }
    UIApplication.shared.open(url, options: [:]) { opened in
        if !opened {
            DispatchQueue.main.async {
                UIApplication.shared.open(URL(string: "https://apps.apple.com/us/app/localdevvpn/id6755608044")!)
            }
        }
    }
}
