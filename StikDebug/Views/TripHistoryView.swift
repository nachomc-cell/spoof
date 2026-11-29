//
//  TripHistoryView.swift
//  Spoof
//
//  Hoja de historial de viajes: tocar repite, deslizar borra o guarda en favoritos.
//

import SwiftUI

struct TripHistoryView: View {
    @ObservedObject var store: TripHistoryStore
    let onRepeat: (TripHistoryEntry) -> Void
    let onFavorite: (TripHistoryEntry) -> Void
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Group {
                if store.entries.isEmpty {
                    ContentUnavailableView(
                        "Sin historial",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Aquí aparecerán los puntos que simules y las rutas que hagas.")
                    )
                } else {
                    List {
                        ForEach(store.entries) { entry in
                            Button { onRepeat(entry) } label: { row(entry) }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { store.remove(id: entry.id) } label: {
                                        Label("Borrar", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading) {
                                    Button { onFavorite(entry) } label: {
                                        Label("Favorito", systemImage: "star")
                                    }
                                    .tint(.yellow)
                                }
                        }
                    }
                }
            }
            .navigationTitle("Historial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !store.entries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Borrar todo", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("¿Borrar todo el historial?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Borrar todo", role: .destructive) { store.clearAll() }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }

    private func row(_ entry: TripHistoryEntry) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).foregroundStyle(.primary).lineLimit(2)
                Text(detail(entry)).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: entry.kind == .route ? (entry.transportMode?.systemImage ?? "point.topleft.down.curvedto.point.bottomright.up") : "mappin.circle.fill")
                .foregroundStyle(entry.kind == .route ? .blue : .red)
        }
    }

    private func detail(_ entry: TripHistoryEntry) -> String {
        var parts = [entry.date.formatted(.relative(presentation: .named)) + " · " + entry.date.formatted(date: .omitted, time: .shortened)]
        if entry.kind == .route {
            if let mode = entry.transportMode {
                parts.append(mode == .custom && entry.customKmh != nil ? "\(mode.title) \(Int(entry.customKmh!)) km/h" : mode.title)
            }
            if let distance = entry.distance { parts.append(RouteFormat.distance(distance)) }
            if let actual = entry.actualDuration { parts.append(RouteFormat.duration(actual)) }
            else if let planned = entry.plannedDuration { parts.append(RouteFormat.duration(planned)) }
            switch entry.outcome {
            case .finished: parts.append("terminada")
            case .stopped: parts.append("parada")
            case .inProgress: parts.append("en curso")
            case nil: break
            }
        }
        return parts.joined(separator: " · ")
    }
}
