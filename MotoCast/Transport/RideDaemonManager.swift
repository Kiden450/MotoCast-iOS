import Foundation
import RideDaemon

public enum ConnectionPhase: String {
    case disconnected = "Desconectado"
    case connecting = "Conectando..."
    case connected = "Conectado"
    case error = "Error"
}

/// Gestiona la sesión EasyConn/CarbitLink a través de `RideDaemon.xcframework`
/// (generado desde `vincenzobpt/ridedaemon-lib`).
public final class RideDaemonManager: NSObject, ObservableObject, ApiMobileCallbackProtocol {
    @Published public private(set) var phase: ConnectionPhase = .disconnected
    @Published public private(set) var connectedBike: DiscoveredBike?
    @Published public private(set) var negotiatedWidth: Int = 0
    @Published public private(set) var negotiatedHeight: Int = 0
    @Published public private(set) var supportExtendProtocol: Int? = nil
    @Published public private(set) var lastScreenConfJSON: String = ""
    @Published public private(set) var lastError: String = ""
    @Published public private(set) var framesSent: Int = 0
    @Published public private(set) var currentFPS: Double = 0
    @Published public private(set) var logs: [String] = []

    /// Se llama cuando la moto pide refrescar el stream (MediaCtrlChk / cmd 112).
    public var onKeyframeRequested: (() -> Void)?
    /// Se llama cuando se negocia la resolución del TFT en MediaCtrlInit (cmd 16).
    public var onGeometryNegotiated: ((Int, Int) -> Void)?

    private var session: ApiMobileSession?
    private let sessionQueue = DispatchQueue(label: "com.kiden450.motocast.ridedaemon", qos: .userInteractive)
    private var fpsWindowStart = CFAbsoluteTimeGetCurrent()
    private var fpsWindowFrames = 0
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    public func appendLog(_ message: String) {
        let stamp = dateFormatter.string(from: Date())
        let line = "[\(stamp)] \(message)"
        DispatchQueue.main.async {
            self.logs.append(line)
            if self.logs.count > 250 {
                self.logs.removeFirst(self.logs.count - 250)
            }
        }
    }

    public func clearLogs() {
        DispatchQueue.main.async {
            self.logs.removeAll()
        }
    }

    public func connect(to bike: DiscoveredBike, targetFPS: Int) {
        disconnect()

        DispatchQueue.main.async {
            self.phase = .connecting
            self.connectedBike = bike
            self.lastError = ""
            self.framesSent = 0
            self.currentFPS = 0
            self.negotiatedWidth = 0
            self.negotiatedHeight = 0
            self.supportExtendProtocol = nil
            self.lastScreenConfJSON = ""
        }
        appendLog("Conectando a \(bike.ip):\(bike.port) pkg=\(bike.packageName) (\(bike.source))...")

        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            guard let config = ApiNewMobileConfig(nil, targetFPS, 15, 5, 5, 2) else {
                self.reportFatal("No se pudo crear ApiMobileConfig")
                return
            }

            // Ajustes críticos para motos QJMotor / Benelli / Voge / Zontes
            config.proactivePxcHeartbeatEnabled = true
            config.plainVideoFramingAllowed = true
            config.timeZoneID = TimeZone.current.identifier
            config.timeZoneOffsetSeconds = TimeZone.current.secondsFromGMT()

            var sessionErr: NSError?
            let newSession = ApiNewMobileSession(config, self, &sessionErr)
            if let sessionErr = sessionErr {
                self.reportFatal("Error creando sesión: \(sessionErr.localizedDescription)")
                return
            }

            guard let activeSession = newSession else {
                self.reportFatal("ApiNewMobileSession devolvió nil")
                return
            }
            self.session = activeSession

            guard let host = ApiNewStreamHost(bike.ip, bike.port, bike.packageName) else {
                self.reportFatal("No se pudo crear ApiStreamHost")
                return
            }

            do {
                try activeSession.setECHost(host)
                try activeSession.startSession()
                self.appendLog("Sesión EasyConn iniciada correctamente en \(bike.ip):\(bike.port)")
                DispatchQueue.main.async {
                    self.phase = .connected
                }
            } catch {
                self.session = nil
                self.reportFatal("Fallo al iniciar sesión: \(error.localizedDescription)")
            }
        }
    }

    public func disconnect() {
        let existing = session
        session = nil
        if let existing = existing {
            sessionQueue.async {
                try? existing.stopSession()
            }
        }
        DispatchQueue.main.async {
            if self.phase != .disconnected {
                self.appendLog("Sesión desconectada.")
            }
            self.phase = .disconnected
            self.currentFPS = 0
        }
    }

    public func pushH264Frame(_ annexBData: Data) {
        guard !annexBData.isEmpty else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, let activeSession = self.session else { return }
            activeSession.pushFrame(annexBData)
            self.fpsWindowFrames += 1
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - self.fpsWindowStart
            if elapsed >= 1.0 {
                let measuredFPS = Double(self.fpsWindowFrames) / elapsed
                let countDelta = self.fpsWindowFrames
                self.fpsWindowStart = now
                self.fpsWindowFrames = 0
                DispatchQueue.main.async {
                    self.currentFPS = measuredFPS
                    self.framesSent += countDelta
                }
            }
        }
    }

    private func reportFatal(_ msg: String) {
        appendLog("ERROR: \(msg)")
        DispatchQueue.main.async {
            self.phase = .error
            self.lastError = msg
        }
    }

    // MARK: - ApiMobileCallbackProtocol

    public func onError(_ msg: String?, fatal: Bool) {
        let text = msg ?? "Error desconocido"
        appendLog("\(fatal ? "FATAL" : "AVISO") RideDaemon: \(text)")
        if fatal {
            DispatchQueue.main.async {
                self.phase = .error
                self.lastError = text
            }
        }
    }

    public func onEvent(_ time: Int64, source: Int, command: Int, payload: Data?) {
        // source: 2 = PXC, 3 = MediaControl, 4 = Transport (ver ridedaemon-lib hud/core/cfmoto.go)
        if source == 3 {
            handleMediaControlEvent(command: command, payload: payload)
        } else if source == 2 {
            let preview = payload.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let shortPreview = preview.count > 160 ? String(preview.prefix(160)) + "..." : preview
            appendLog("PXC cmd=0x\(String(command, radix: 16)) bytes=\(payload?.count ?? 0) \(shortPreview)")
        } else if source == 4 {
            if command == 1, let p = payload, p.count >= 2 {
                appendLog("Transport VideoFraming: extended=\(p[0]) plainApplied=\(p[1])")
            } else if command == 2, let p = payload, p.count >= 9 {
                var count: UInt64 = 0
                for i in 1..<9 {
                    count = (count << 8) | UInt64(p[i])
                }
                appendLog("Transport VideoPulls: phase=\(p[0]) pulls=\(count)")
            } else {
                appendLog("Transport cmd=\(command) bytes=\(payload?.count ?? 0)")
            }
        }
    }

    public func onStopped() {
        appendLog("RideDaemon notificó cierre de sesión (onStopped).")
        session = nil
        DispatchQueue.main.async {
            if self.phase != .error {
                self.phase = .disconnected
            }
            self.currentFPS = 0
        }
    }

    private func handleMediaControlEvent(command: Int, payload: Data?) {
        switch command {
        case 16: // MediaCtrlInit (REQ_RV_CONFIG_CAPTURE)
            var width = 0
            var height = 0
            var extProto: Int? = nil
            if let p = payload, p.count >= 4 {
                let rawW = UInt16(p[0]) | (UInt16(p[1]) << 8)
                let rawH = UInt16(p[2]) | (UInt16(p[3]) << 8)
                width = Int(rawW & ~0x0F)
                height = Int(rawH & ~0x0F)
                if p.count >= 30 {
                    extProto = Int(p[29])
                }
                appendLog("MediaCtrlInit (16): raw=\(rawW)x\(rawH) aligned=\(width)x\(height) extendProtocol=\(extProto.map(String.init) ?? "?")")
            } else {
                appendLog("MediaCtrlInit (16): payload=\(payload?.count ?? 0) bytes")
            }
            DispatchQueue.main.async {
                if width >= 64 && height >= 64 {
                    self.negotiatedWidth = width
                    self.negotiatedHeight = height
                }
                self.supportExtendProtocol = extProto
                if width >= 64 && height >= 64 {
                    self.onGeometryNegotiated?(width, height)
                }
            }

        case 96: // MediaCtrlScreenConf
            let json = payload.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            appendLog("MediaCtrlScreenConf (96): \(json)")
            DispatchQueue.main.async {
                self.lastScreenConfJSON = json
            }

        case 112: // MediaCtrlChk (STREAM_START -> pide IDR inmediato)
            appendLog("MediaCtrlChk (112): Moto solicita keyframe IDR inmediato")
            onKeyframeRequested?()

        default:
            appendLog("MediaCtrl cmd=\(command) bytes=\(payload?.count ?? 0)")
        }
    }

    public func exportDiagnostics(config: StreamConfig, activeEncoder: String, extensionInfo: String) -> String {
        let bikeStr = connectedBike.map { "\($0.ip):\($0.port) pkg=\($0.packageName) (\($0.source))" } ?? "ninguna"
        let lines = [
            "=== MotoCast Diagnostics ===",
            "Fecha: \(ISO8601DateFormatter().string(from: Date()))",
            "Fase: \(phase.rawValue)",
            "Moto: \(bikeStr)",
            "Resolución negociada (cmd 16): \(negotiatedWidth)x\(negotiatedHeight)",
            "supportExtendProtocol: \(supportExtendProtocol.map(String.init) ?? "no recibido")",
            "MediaCtrlScreenConf (cmd 96): \(lastScreenConfJSON.isEmpty ? "no recibido" : lastScreenConfJSON)",
            "Codificador activo: \(activeEncoder)",
            "FPS saliente: \(String(format: "%.1f", currentFPS)) | Frames enviados: \(framesSent)",
            "Escalado: \(config.scaleMode.rawValue) | Comp. aspecto: \(String(format: "%.2f", config.aspectCompensation)) | Rotación: \(config.rotation.rawValue)°",
            "Márgenes: T=\(config.margins.top) B=\(config.margins.bottom) L=\(config.margins.left) R=\(config.margins.right)",
            "Preset resolución: \(config.resolutionPreset.rawValue)",
            "Extensión ReplayKit: \(extensionInfo)",
            "Último error: \(lastError.isEmpty ? "ninguno" : lastError)",
            "",
            "--- Log reciente ---"
        ] + logs.suffix(80)
        return lines.joined(separator: "\n")
    }
}
