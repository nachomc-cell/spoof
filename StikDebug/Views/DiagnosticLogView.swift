//
//  DiagnosticLogView.swift
//  Spoof
//
//  Ajustes ▸ Diagnóstico: resumen del registro del día, exportación de los
//  archivos (hoja de compartir) y borrado.
//

import SwiftUI

/// Resumen calculado leyendo un archivo .jsonl del registro.
struct DiagnosticSummary {
    var sendsOK = 0
    var sendsFailed = 0
    var mismatches = 0
    var preSim = 0
    var ffiErrors = 0
    var tunnelWarnings = 0
    var dvtOpens = 0
    var firstEvent: String?
    var lastEvent: String?
    var lastFailure: String?

    static func load(from url: URL) -> DiagnosticSummary {
        var summary = DiagnosticSummary()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return summary }
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let event = obj["ev"] as? String else { continue }
            let time = obj["t"] as? String
            if summary.firstEvent == nil { summary.firstEvent = time }
            summary.lastEvent = time
            switch event {
            case "send":
                if (obj["result"] as? String) == "ok" {
                    summary.sendsOK += 1
                } else {
                    summary.sendsFailed += 1
                    summary.lastFailure = time
                }
            case "selfcheck":
                if (obj["mismatch"] as? Bool) == true { summary.mismatches += 1 }
                if (obj["kind"] as? String) == "pre_sim" { summary.preSim += 1 }
            case "ffi_error":
                summary.ffiErrors += 1
                summary.lastFailure = time
            case "tunnel":
                if (obj["level"] as? String) == "warning" { summary.tunnelWarnings += 1 }
            case "dvt_open":
                summary.dvtOpens += 1
            default:
                break
            }
        }
        return summary
    }
}

struct DiagnosticLogView: View {
    @State private var files: [URL] = []
    @State private var summary: DiagnosticSummary?
    @State private var isLoading = false
    @State private var showDeleteConfirmation = false

    var body: some View {
        List {
            Section {
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Leyendo el registro…").foregroundStyle(.secondary)
                    }
                } else if let summary, let today = files.first {
                    summaryRows(summary, file: today)
                } else {
                    Text("Todavía no hay registro.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Resumen del último día")
            }

            Section {
                if files.isEmpty {
                    Text("No hay archivos.").foregroundStyle(.secondary)
                } else {
                    ShareLink(items: files) {
                        Label("Exportar todos (\(files.count))", systemImage: "square.and.arrow.up.on.square")
                    }
                    ForEach(files, id: \.self) { url in
                        ShareLink(item: url) {
                            HStack {
                                Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
                                Spacer()
                                Text(Self.fileSize(url)).foregroundStyle(.secondary).font(.caption)
                            }
                        }
                    }
                }
            } header: {
                Text("Archivos")
            } footer: {
                Text("Un archivo por día; se guardan \(DiagnosticLog.retentionDays) días. Contiene tu ubicación real en algunos eventos: no lo compartas en público.")
            }

            Section {
                Button("Borrar registros", role: .destructive) {
                    showDeleteConfirmation = true
                }
                .disabled(files.isEmpty)
            }
        }
        .navigationTitle("Diagnóstico")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task { await reload() }
        .confirmationDialog("¿Borrar todos los registros?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) {
                DiagnosticLog.shared.deleteAllLogs {
                    Task { await reload() }
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("No se puede deshacer.")
        }
    }

    @ViewBuilder
    private func summaryRows(_ s: DiagnosticSummary, file: URL) -> some View {
        LabeledContent("Día", value: file.deletingPathExtension().lastPathComponent)
        LabeledContent("Envíos correctos", value: "\(s.sendsOK)")
        LabeledContent("Envíos fallidos") {
            Text("\(s.sendsFailed)").foregroundStyle(s.sendsFailed > 0 ? .red : .secondary)
        }
        LabeledContent("Discrepancias (posible fuga)") {
            Text("\(s.mismatches)").foregroundStyle(s.mismatches > 0 ? .orange : .secondary)
        }
        LabeledContent("Lecturas previas (pre_sim)", value: "\(s.preSim)")
        LabeledContent("Errores de idevice", value: "\(s.ffiErrors)")
        LabeledContent("Avisos del túnel", value: "\(s.tunnelWarnings)")
        LabeledContent("Sesiones DVT abiertas", value: "\(s.dvtOpens)")
        if let first = s.firstEvent { LabeledContent("Primer evento", value: Self.shortTime(first)) }
        if let last = s.lastEvent { LabeledContent("Último evento", value: Self.shortTime(last)) }
        if let failure = s.lastFailure { LabeledContent("Último fallo", value: Self.shortTime(failure)) }
    }

    private func reload() async {
        isLoading = true
        let result = await Task.detached(priority: .userInitiated) { () -> ([URL], DiagnosticSummary?) in
            let files = DiagnosticLog.shared.logFiles()
            return (files, files.first.map(DiagnosticSummary.load(from:)))
        }.value
        files = result.0
        summary = result.1
        isLoading = false
    }

    /// "2026-11-28T22:36:05.123+01:00" -> "22:36:05"
    private static func shortTime(_ iso: String) -> String {
        guard let tIndex = iso.firstIndex(of: "T") else { return iso }
        return String(iso[iso.index(after: tIndex)...].prefix(8))
    }

    private static func fileSize(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
