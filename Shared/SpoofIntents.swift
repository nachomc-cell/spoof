//
//  SpoofIntents.swift
//  Spoof (app y SpoofWidget)
//
//  App Intents de los botones del widget (y de Atajos).
//
//  Detener y Pausar son LiveActivityIntent: el sistema ejecuta perform() en
//  el proceso de la app (que sigue viva en segundo plano mientras simula),
//  no en el del widget, que no puede hablar con el servicio DVT. Desde ahí
//  se avisa a MapSelectionView con NotificationCenter.
//
//  Los que abren la app dejan la acción en el App Group y la app la recoge
//  al pasar a primer plano.
//

import AppIntents
import Foundation

struct StopSimulationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Detener simulación"
    static var description = IntentDescription("Detiene la simulación de ubicación de Spoof.")

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .stopSimulationRequested, object: nil)
        }
        return .result()
    }
}

struct PauseSimulationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Pausar o reanudar la ruta"
    static var description = IntentDescription("Pausa la ruta simulada en curso, o la reanuda si ya estaba en pausa.")

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .togglePauseRequested, object: nil)
        }
        return .result()
    }
}

struct StartLastLocationIntent: AppIntent {
    static var title: LocalizedStringResource = "Simular la última ubicación"
    static var description = IntentDescription("Abre Spoof y vuelve a simular el último punto usado.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        await requestAppAction("last")
        return .result()
    }
}

struct OpenFavoritesIntent: AppIntent {
    static var title: LocalizedStringResource = "Abrir favoritos"
    static var description = IntentDescription("Abre Spoof en la lista de favoritos.")
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        await requestAppAction("favorites")
        return .result()
    }
}

/// Deja la acción en el App Group y avisa por si se ejecuta en la propia app.
@MainActor
private func requestAppAction(_ action: String) {
    SpoofSharedStore.setPendingAction(action)
    NotificationCenter.default.post(name: .spoofAppActionRequested, object: nil)
}
