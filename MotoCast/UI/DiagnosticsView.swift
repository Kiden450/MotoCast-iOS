import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var store: MotoCastStore
    @State private var copiedToast = false

    var body: some View {
        NavigationStack {
            List {
                Section("Estado de protocolo (QJMotor SRT 450 RX)") {
                    row("Fase", store.daemon.phase.rawValue)
                    row("IP / Puerto", store.daemon.connectedBike.map { "\($0.ip):\($0.port)" } ?? "—")
                    row("Paquete", store.daemon.connectedBike?.packageName ?? "—")
                    row("Resolución cmd 16", store.daemon.negotiatedWidth > 0 ? "\(store.daemon.negotiatedWidth) × \(store.daemon.negotiatedHeight)" : "Sin negociar")
                    row("supportExtendProtocol", store.daemon.supportExtendProtocol.map(String.init) ?? "—")
                    row("Codificador activo", store.activeEncoderText)
                    row("FPS / Frames", "\(String(format: "%.1f", store.daemon.currentFPS)) fps · \(store.daemon.framesSent)")
                    row("Extensión ReplayKit", BroadcastExtensionDetector.describe())
                }

                if !store.daemon.lastScreenConfJSON.isEmpty {
                    Section("MediaCtrlScreenConf (cmd 96)") {
                        Text(store.daemon.lastScreenConfJSON)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section("Acciones") {
                    Button {
                        let report = store.daemon.exportDiagnostics(
                            config: store.config,
                            activeEncoder: store.activeEncoderText,
                            extensionInfo: BroadcastExtensionDetector.describe()
                        )
                        UIPasteboard.general.string = report
                        copiedToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            copiedToast = false
                        }
                    } label: {
                        Label(copiedToast ? "¡Diagnóstico copiado!" : "Copiar diagnóstico para feedback", systemImage: copiedToast ? "checkmark.circle.fill" : "doc.on.doc")
                            .foregroundStyle(Color.emeraldAccent)
                    }

                    Button("Limpiar registro", role: .destructive) {
                        store.daemon.clearLogs()
                    }
                }

                Section("Registro en vivo") {
                    if store.daemon.logs.isEmpty {
                        Text("Sin eventos todavía.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(store.daemon.logs.suffix(60).reversed().enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.bgDark.ignoresSafeArea())
            .navigationTitle("Diagnóstico")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
