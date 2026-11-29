//
//  OnboardingView.swift
//  Spoof
//
//  Tutorial de bienvenida (Fase 3, pasos 4 y 5). Se muestra al primer inicio
//  (UserDefaults "hasSeenOnboarding") y desde Ajustes ▸ Ayuda ▸ Ver tutorial
//  otra vez. La pantalla 6 es el aviso destacado "¡No cierres la app!".
//

import SwiftUI

enum OnboardingKeys {
    static let hasSeenOnboarding = "hasSeenOnboarding"
}

struct OnboardingView: View {
    @AppStorage(OnboardingKeys.hasSeenOnboarding) private var hasSeenOnboarding = false
    @State private var page = 0
    @State private var showShortcutSetup = false

    private let pageCount = 7

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(colors: [Color(white: 0.10), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            TabView(selection: $page) {
                WelcomePage { next() }.tag(0)
                RequirementsPage { showShortcutSetup = true }.tag(1)
                ConnectPage().tag(2)
                FixedPointPage().tag(3)
                RoutePage().tag(4)
                DoNotClosePage().tag(5)
                TipsPage { finish() }.tag(6)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Barra inferior propia (puntos + Siguiente): el contenido de cada
            // página termina encima y nada queda tapado por los puntos.
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 14) {
                    HStack(spacing: 8) {
                        ForEach(0..<pageCount, id: \.self) { index in
                            Circle()
                                .fill(index == page ? Color.white : Color.white.opacity(0.3))
                                .frame(width: 7, height: 7)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: page)
                    if page > 0 && page < pageCount - 1 {
                        Button(action: next) {
                            Text("Siguiente").font(.headline)
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding(.horizontal, 28)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
                .background(.black.opacity(0.6))
            }

            if page < pageCount - 1 {
                Button("Saltar") { finish() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showShortcutSetup) {
            RequiredShortcutsSheet()
        }
    }

    private func next() {
        withAnimation(.easeInOut(duration: 0.35)) { page = min(page + 1, pageCount - 1) }
    }

    private func finish() {
        hasSeenOnboarding = true
    }
}

// MARK: - Estructura común

/// Página estándar: icono, título y textos, con entrada suave.
private struct OnboardingPage<Icon: View, Content: View>: View {
    let title: String
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let content: () -> Content
    @State private var appeared = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 70)
                icon()
                    .scaleEffect(appeared ? 1 : 0.8)
                    .opacity(appeared ? 1 : 0)
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .multilineTextAlignment(.center)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 12)
                content()
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 18)
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.05)) { appeared = true }
        }
        .onDisappear { appeared = false }
    }
}

private struct PageIcon: View {
    let systemName: String
    var color: Color = .blue

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 64, weight: .semibold))
            .foregroundStyle(color.gradient)
            .frame(width: 120, height: 120)
            .background(color.opacity(0.12), in: Circle())
    }
}

private struct Paragraph: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding(.top, 8)
    }
}

// MARK: - 1. Bienvenida

private struct WelcomePage: View {
    let onStart: () -> Void
    @State private var logoIn = false

    var body: some View {
        OnboardingPage(title: "Bienvenido a Spoof") {
            Image("Spoof")
                .resizable().scaledToFit()
                .frame(width: 130, height: 130)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .shadow(color: .blue.opacity(0.35), radius: 24)
                .scaleEffect(logoIn ? 1 : 0.4)
                .rotationEffect(.degrees(logoIn ? 0 : -12))
                .onAppear {
                    withAnimation(.spring(response: 0.7, dampingFraction: 0.6)) { logoIn = true }
                }
        } content: {
            Paragraph("Simula tu ubicación GPS a nivel de sistema: las apps del iPhone verán la ubicación que tú elijas.")
            PrimaryButton(title: "Empezar →", action: onStart)
        }
    }
}

// MARK: - 2. Requisitos

private struct RequirementsPage: View {
    let onConfigureShortcut: () -> Void

    var body: some View {
        OnboardingPage(title: "Requisitos") {
            PageIcon(systemName: "checklist", color: .green)
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                Requirement(
                    title: "DDI (Developer Disk Image) montada",
                    detail: "La imagen de desarrollador de iOS. Spoof la descarga y la monta sola al conectar; solo hace falta la primera vez tras reiniciar."
                )
                Requirement(
                    title: "Modo avión activado (o Atajo configurado)",
                    detail: "Solo con datos móviles: unos segundos en modo avión para abrir la conexión. Con un Atajo, Spoof lo activa y desactiva por ti."
                )
                Requirement(
                    title: "LocalDevVPN activa",
                    detail: "La VPN local por la que Spoof habla con el propio iPhone. Déjala activada mientras simulas."
                )
            }
            Button(action: onConfigureShortcut) {
                Label("Configurar atajos necesarios", systemImage: "square.2.layers.3d")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
    }
}

private struct Requirement: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Atajos que usa Spoof, con enlace para añadirlos desde iCloud.
struct RequiredShortcut: Identifiable {
    let name: String
    let detail: String
    let url: URL
    var id: String { name }

    static let all: [RequiredShortcut] = [
        RequiredShortcut(name: "ModoAvionOn", detail: "Activa el modo avión para abrir la conexión con datos móviles.",
                         url: URL(string: "https://www.icloud.com/shortcuts/337ff07a7bf3494fa759bdb925b14b4a")!),
        RequiredShortcut(name: "ModoAvionOff", detail: "Desactiva el modo avión cuando ya está conectado.",
                         url: URL(string: "https://www.icloud.com/shortcuts/4ce7d078cafc4f3ea5dd3b07f81edbde")!),
        RequiredShortcut(name: "TurnOnData", detail: "Activa los datos móviles.",
                         url: URL(string: "https://www.icloud.com/shortcuts/2b676dc4461648d394c091e6ba06f0b6")!),
        RequiredShortcut(name: "TurnOffData", detail: "Desactiva los datos móviles.",
                         url: URL(string: "https://www.icloud.com/shortcuts/f6b88fc6c4364b8cb20eacf5388f36a4")!),
        RequiredShortcut(name: "VPNOn", detail: "Conecta LocalDevVPN si está desactivada.",
                         url: URL(string: "https://www.icloud.com/shortcuts/807004ef6e09467faed81a2ff3a7838c")!)
    ]
}

/// "Configurar atajos necesarios": enlaces de los atajos y activación del
/// modo avión automático (mismas claves que Ajustes).
struct RequiredShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(ConnectFlow.Keys.useShortcuts) private var useShortcuts = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(RequiredShortcut.all) { shortcut in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(shortcut.name).font(.headline)
                                Text(shortcut.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Añadir") { openURL(shortcut.url) }
                                .buttonStyle(.bordered)
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                } header: {
                    Text("Atajos")
                } footer: {
                    Text("Cada enlace abre el atajo en Atajos; toca «Añadir atajo» y no le cambies el nombre: Spoof los ejecuta por su nombre.")
                }
                Section {
                    Toggle("Modo avión automático", isOn: $useShortcuts)
                } footer: {
                    Text("Con solo datos móviles, Spoof ejecuta ModoAvionOn y ModoAvionOff por ti. Puedes cambiarlo en Ajustes ▸ Modo avión automático.")
                }
            }
            .navigationTitle("Atajos necesarios")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 3. Conectar

private struct ConnectPage: View {
    var body: some View {
        OnboardingPage(title: "Conectar al dispositivo") {
            HStack(spacing: 14) {
                Image(systemName: "iphone")
                    .font(.system(size: 58, weight: .regular))
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.blue)
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 50, weight: .regular))
                    .foregroundStyle(.blue.gradient)
            }
            .frame(height: 120)
        } content: {
            Paragraph("Spoof se conecta al servicio de simulación de ubicación (DVT) de tu propio iPhone a través de la VPN local. No hace falta ningún ordenador.")
            Paragraph("La primera vez puede tardar unos segundos mientras se prepara la imagen de desarrollador.")
        }
    }
}

// MARK: - 4. Punto fijo

private struct FixedPointPage: View {
    var body: some View {
        OnboardingPage(title: "Punto fijo") {
            PageIcon(systemName: "mappin.and.ellipse", color: .green)
        } content: {
            Paragraph("Toca en el mapa (o busca un lugar) para elegir una ubicación y pulsa Simular. Tu GPS cambiará a ese punto al instante.")
            Paragraph("La ubicación se reenvía automáticamente cada 4 segundos para mantenerla estable.")
        }
    }
}

// MARK: - 5. Ruta

private struct RoutePage: View {
    var body: some View {
        OnboardingPage(title: "Simulación de ruta") {
            PageIcon(systemName: "point.topleft.down.curvedto.point.bottomright.up", color: .blue)
        } content: {
            Paragraph("Pulsa el botón de ruta, elige origen y destino, el modo (andar, bici, coche, bus) y pulsa IR. Spoof simulará el movimiento de forma realista.")
            Paragraph("Respeta los límites de velocidad reales, reduce en las curvas y simula la aceleración y la frenada.")
        }
    }
}

// MARK: - 6. ¡No cierres la app! (paso 4)

private struct DoNotClosePage: View {
    @State private var appeared = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 16)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 76, weight: .bold))
                    .foregroundStyle(.black, .yellow)
                    .shadow(color: .orange.opacity(0.6), radius: 18)
                    .scaleEffect(appeared ? 1 : 0.6)
                    .rotationEffect(.degrees(appeared ? 0 : -8))

                Text("¡No cierres la app!")
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .foregroundStyle(.yellow)
                    .multilineTextAlignment(.center)

                Text("Mientras Spoof esté simulando tu ubicación, la app debe permanecer abierta en segundo plano. Si la cierras del todo (deslizando hacia arriba en el multitarea), la simulación se detendrá inmediatamente y tu ubicación real volverá a ser visible.")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                    Text("Puedes bloquear la pantalla o cambiar a otras apps sin problema. Solo no la elimines del multitarea.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Spacer(minLength: 16)
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(colors: [Color.orange.opacity(0.32), Color.yellow.opacity(0.14)],
                                         startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.orange, lineWidth: 2.5)
            )
            .padding(.horizontal, 16)
            .padding(.top, 50)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.55)) { appeared = true }
        }
        .onDisappear { appeared = false }
    }
}

// MARK: - 7. Consejos finales

private struct TipsPage: View {
    let onDone: () -> Void

    var body: some View {
        OnboardingPage(title: "Últimos consejos") {
            PageIcon(systemName: "sparkles", color: .purple)
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                Tip(systemImage: "square.grid.2x2.fill", text: "Añade el widget a tu pantalla de inicio para controlar Spoof de un vistazo.")
                Tip(systemImage: "capsule.fill", text: "La Isla Dinámica te mostrará el estado de la simulación en todo momento.")
                Tip(systemImage: "arrow.counterclockwise", text: "Puedes volver a ver este tutorial desde Ajustes.")
            }
            PrimaryButton(title: "¡Listo!", action: onDone)
        }
    }
}

private struct Tip: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3).foregroundStyle(.purple)
                .frame(width: 28)
            Text(text).font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
