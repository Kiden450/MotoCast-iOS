import Foundation
import RideDaemon

public enum ConnectionPhase: String {
    case disconnected = "Desconectado"
    case connecting = "Conectando..."
    case connected = "Conectado"
    case error = "Error"
}

/// Gestiona la sesión EasyConn/CarbitLink a través de `RideDaemon.xcframework`
/// y persiste en disco el último diagnóstico de sesión para que no se pierda
/// al cerrar la app al llegar a casa.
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
    @Published public private(set) var clockQueryCount: Int = 0
    @Published public private(set) var heartbeatCount: Int = 0
    @Published public private(set) var videoPullCount: UInt64 = 0
    @Published public private(set) var measuredPullHz: Double = 0
    @Published public private(set) var avgFrameBytes: Int = 0
    @Published public private(set) var lastFrameBytes: Int = 0
    @Published public private(set) var mirrorFrameCount: Int = 0
    @Published public private(set) var carPlayFrameCount: Int = 0
    @Published public private(set) var logs: [String] = []
    @Published public private(set) var savedSessionReport: String = ""

    public var onKeyframeRequested: (() -> Void)?
    public var onGeometryNegotiated: ((Int, Int) -> Void)?

    private var session: ApiMobileSession?
    private let sessionQueue = DispatchQueue(label: "com.kiden450.motocast.ridedaemon", qos: .userInteractive)
    private let persistQueue = DispatchQueue(label: "com.kiden450.motocast.diagnostics.disk", qos: .utility)
    private var fpsWindowStart = CFAbsoluteTimeGetCurrent()
    private var fpsWindowFrames = 0
    private var totalFrameBytes: Int64 = 0
    private var totalFramesCount: Int64 = 0
    private var lastPullSampleTime: CFAbsoluteTime = 0
    private var lastPullSampleCount: UInt64 = 0
    private var lastPersistTime: CFAbsoluteTime = 0
    private var snapshotConfig = StreamConfig()
    private var snapshotEncoder = ActiveEncoderKind.idle.rawValue
    private var snapshotExtInfo = ""

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static var reportFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("last_session_diagnostics.txt")
    }

    public override init() {
        super.init()
        loadSavedSession()
    }

    public func updateSnapshotContext(config: StreamConfig, activeEncoder: String, extensionInfo: String) {
        snapshotConfig = config
        snapshotEncoder = activeEncoder
        snapshotExtInfo = extensionInfo
    }

    public func loadSavedSession() {
        if let text = try? String(contentsOf: Self.reportFileURL, encoding: .utf8), !text.isEmpty {
            DispatchQueue.main.async {
                self.savedSessionReport = text
            }
        }
    }

    public func clearSavedSession() {
        try? FileManager.default.removeItem(at: Self.reportFileURL)
        DispatchQueue.main.async {
            self.savedSessionReport = ""
        }
    }

    private func persistSnapshotIfNeeded(force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force && now - lastPersistTime < 2.0 {
            return
        }
        lastPersistTime = now
        let report = buildReportString(includeSavedHeader: false)
        persistQueue.async {
            try? report.write(to: Self.reportFileURL, atomically: true, encoding: .utf8)
            DispatchQueue.main.async {
                self.savedSessionReport = report
            }
        }
    }

    public func appendLog(_ message: String) {
        let stamp = dateFormatter.string(from: Date())
        let line = "[\(stamp)] \(message)"
        DispatchQueue.main.async {
            self.logs.append(line)
            if self.logs.count > 250 {
                self.logs.removeFirst(self.logs.count - 250)
            }
            if message.contains("[Loopback]") || message.contains("[Broadcast]") || message.contains("ERROR") || message.contains("FATAL") || message.contains("[GPX]") {
                self.persistSnapshotIfNeeded(force: message.contains("Primer frame"))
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
            self.clockQueryCount = 0
            self.heartbeatCount = 0
            self.videoPullCount = 0
            self.measuredPullHz = 0
            self.avgFrameBytes = 0
            self.lastFrameBytes = 0
            self.mirrorFrameCount = 0
            self.carPlayFrameCount = 0
            self.totalFrameBytes = 0
            self.totalFramesCount = 0
            self.lastPullSampleTime = 0
            self.lastPullSampleCount = 0
            self.negotiatedWidth = 0
            self.negotiatedHeight = 0
            self.supportExtendProtocol = nil
            self.lastScreenConfJSON = ""
            self.persistSnapshotIfNeeded(force: true)
        }
        appendLog("Conectando a \(bike.ip):\(bike.port) pkg=\(bike.packageName) (\(bike.source))...")

        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            // Pasar 60 fps a RideDaemon para que su interval interno (16.6 ms) NO frene nunca
            // el reloj de sondeo real de la moto (~30 Hz en QJMotor SRT 450 RX).
            guard let config = ApiNewMobileConfig(nil, 60, 15, 5, 5, 2) else {
                self.reportFatal("No se pudo crear ApiMobileConfig")
                return
            }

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
                try activeSession.start()
                self.appendLog("Sesión EasyConn iniciada correctamente en \(bike.ip):\(bike.port)")
                DispatchQueue.main.async {
                    self.phase = .connected
                    self.persistSnapshotIfNeeded(force: true)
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
                try? existing.stop()
            }
        }
        DispatchQueue.main.async {
            if self.phase != .disconnected {
                self.appendLog("Sesión desconectada.")
                self.persistSnapshotIfNeeded(force: true)
            }
            self.phase = .disconnected
            self.currentFPS = 0
        }
    }

    public func pushH264Frame(_ annexBData: Data, source: String = "other") {
        guard !annexBData.isEmpty else { return }
        sessionQueue.async { [weak self] in
            guard let self = self, let activeSession = self.session else { return }
            activeSession.pushFrame(annexBData)
            let byteCount = annexBData.count
            self.totalFrameBytes += Int64(byteCount)
            self.totalFramesCount += 1
            self.fpsWindowFrames += 1
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - self.fpsWindowStart
            if elapsed >= 1.0 {
                let measuredFPS = Double(self.fpsWindowFrames) / elapsed
                let countDelta = self.fpsWindowFrames
                let avgB = self.totalFramesCount > 0 ? Int(self.totalFrameBytes / self.totalFramesCount) : 0
                self.fpsWindowStart = now
                self.fpsWindowFrames = 0
                DispatchQueue.main.async {
                    self.currentFPS = measuredFPS
                    self.framesSent += countDelta
                    self.avgFrameBytes = avgB
                    self.lastFrameBytes = byteCount
                    if source == "mirror" {
                        self.mirrorFrameCount += countDelta
                    } else if source == "carplay" {
                        self.carPlayFrameCount += countDelta
                    }
                    self.persistSnapshotIfNeeded(force: false)
                }
            }
        }
    }

    private func reportFatal(_ msg: String) {
        appendLog("ERROR: \(msg)")
        DispatchQueue.main.async {
            self.phase = .error
            self.lastError = msg
            self.persistSnapshotIfNeeded(force: true)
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
                self.persistSnapshotIfNeeded(force: true)
            }
        }
    }

    public func onEvent(_ time: Int64, source: Int, command: Int, payload: Data?) {
        if source == 3 {
            handleMediaControlEvent(command: command, payload: payload)
        } else if source == 2 {
            // Evitar saturar el log con consultas periódicas de reloj (0x10450/0x10451) y heartbeats (0x70000001)
            if command == 0x10450 || command == 0x10451 {
                if command == 0x10450 {
                    DispatchQueue.main.async { self.clockQueryCount += 1 }
                }
                return
            }
            if command == 0x70000001 {
                DispatchQueue.main.async { self.heartbeatCount += 1 }
                return
            }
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
                let phase = p[0]
                let now = CFAbsoluteTimeGetCurrent()
                var hz = self.measuredPullHz
                if self.lastPullSampleTime > 0 && count > self.lastPullSampleCount {
                    let dt = now - self.lastPullSampleTime
                    if dt >= 0.5 {
                        hz = Double(count - self.lastPullSampleCount) / dt
                    }
                }
                self.lastPullSampleTime = now
                self.lastPullSampleCount = count
                DispatchQueue.main.async {
                    self.videoPullCount = count
                    self.measuredPullHz = hz
                }
                if phase != 2 {
                    appendLog("Transport VideoPulls: phase=\(phase) pulls=\(count) (\(String(format: "%.1f", hz)) Hz)")
                }
            } else {
                appendLog("Transport cmd=\(command) bytes=\(payload?.count ?? 0)")
            }
        }
    }

    public func onStopped() {
        appendLog("RideDaemon notificó cierre de sesión (onStopped).")
        session = nil
        DispatchQueue.main.async {
            self.persistSnapshotIfNeeded(force: true)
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
                self.persistSnapshotIfNeeded(force: true)
                if width >= 64 && height >= 64 {
                    self.onGeometryNegotiated?(width, height)
                }
            }

        case 96: // MediaCtrlScreenConf
            let json = payload.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            appendLog("MediaCtrlScreenConf (96): \(json)")
            DispatchQueue.main.async {
                self.lastScreenConfJSON = json
                self.persistSnapshotIfNeeded(force: true)
            }

        case 112: // MediaCtrlChk
            appendLog("MediaCtrlChk (112): Moto solicita keyframe IDR inmediato")
            onKeyframeRequested?()

        default:
            appendLog("MediaCtrl cmd=\(command) bytes=\(payload?.count ?? 0)")
        }
    }

    private func buildReportString(includeSavedHeader: Bool) -> String {
        let bikeStr = connectedBike.map { "\($0.ip):\($0.port) pkg=\($0.packageName) (\($0.source))" } ?? "ninguna"
        let header = includeSavedHeader ? "=== MotoCast Diagnostics (actual) ===" : "=== MotoCast Última Sesión Guardada ==="
        let lines = [
            header,
            "Fecha: \(ISO8601DateFormatter().string(from: Date()))",
            "Fase: \(phase.rawValue)",
            "Moto: \(bikeStr)",
            "Resolución negociada (cmd 16): \(negotiatedWidth)x\(negotiatedHeight)",
            "supportExtendProtocol: \(supportExtendProtocol.map(String.init) ?? "no recibido")",
            "MediaCtrlScreenConf (cmd 96): \(lastScreenConfJSON.isEmpty ? "no recibido" : lastScreenConfJSON)",
            "Codificador activo: \(snapshotEncoder)",
            "FPS saliente: \(String(format: "%.1f", currentFPS)) | Frames enviados: \(framesSent) (Mirror: \(mirrorFrameCount), CarPlay: \(carPlayFrameCount))",
            "Pulls moto: \(videoPullCount) (\(String(format: "%.1f", measuredPullHz)) Hz) | Clock q: \(clockQueryCount) | Heartbeats: \(heartbeatCount)",
            "Tamaño frame: avg \(String(format: "%.1f", Double(avgFrameBytes) / 1024.0)) KB | último \(String(format: "%.1f", Double(lastFrameBytes) / 1024.0)) KB",
            "Escalado: \(snapshotConfig.scaleMode.rawValue) | Comp. aspecto: \(String(format: "%.2f", snapshotConfig.aspectCompensation)) | Rotación: \(snapshotConfig.rotation.rawValue)°",
            "Perfil H.264: \(snapshotConfig.useBaselineProfile ? "Baseline" : "Main") | Bitrate: \(String(format: "%.1f", snapshotConfig.bitrateMbps)) Mbps | Mirror FPS: \(snapshotConfig.mirrorFPS)",
            "Mapa CarPlay: \(snapshotConfig.mapStyle.rawValue) | Zoom: \(snapshotConfig.mapZoom)",
            "Márgenes: T=\(snapshotConfig.margins.top) B=\(snapshotConfig.margins.bottom) L=\(snapshotConfig.margins.left) R=\(snapshotConfig.margins.right)",
            "Preset resolución: \(snapshotConfig.resolutionPreset.rawValue)",
            "Extensión ReplayKit: \(snapshotExtInfo)",
            "Último error: \(lastError.isEmpty ? "ninguno" : lastError)",
            "",
            "--- Log reciente ---"
        ] + logs.suffix(80)
        return lines.joined(separator: "\n")
    }

    public func exportDiagnostics(config: StreamConfig, activeEncoder: String, extensionInfo: String) -> String {
        updateSnapshotContext(config: config, activeEncoder: activeEncoder, extensionInfo: extensionInfo)
        let current = buildReportString(includeSavedHeader: true)
        if connectedBike == nil && !savedSessionReport.isEmpty {
            return current + "\n\n" + savedSessionReport
        }
        return current
    }
}
