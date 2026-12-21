import ReplayKit
import Network
import VideoToolbox
import CoreImage
import CoreVideo
import CoreMedia

/// Extensión ReplayKit ligera (<25 MB RAM) que captura la pantalla completa del iPhone,
/// la escala (por defecto estirada para llenar el TFT sin franjas negras), la codifica
/// en H.264 Annex-B con VideoToolbox y la envía a la app principal por `127.0.0.1:59420`.
final class SampleHandler: RPBroadcastSampleHandler {
    private let networkQueue = DispatchQueue(label: "com.kiden450.motocast.broadcast.net", qos: .userInteractive)
    private let encoderQueue = DispatchQueue(label: "com.kiden450.motocast.broadcast.enc", qos: .userInteractive)

    private var connection: NWConnection?
    private let decoder = LoopbackFrameDecoder()
    private let encoder = HardwareH264Encoder()
    private var transferSession: VTPixelTransferSession?
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    // CIContext reutilizable solo si hay rotación o márgenes activos
    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    private var config = MirrorHandshakeConfig(
        width: 480,
        height: 640,
        fps: 24,
        bitrateBps: 2_000_000,
        scaleMode: .stretch,
        rotation: .deg0,
        margins: EdgeMargins()
    )
    private let configLock = NSLock()
    private var isConnected = false
    private var lastFrameTimestamp: CFTimeInterval = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transferSession)

        encoder.onEncodedFrame = { [weak self] annexB, _ in
            guard let self = self else { return }
            let packet = LoopbackProtocol.encode(type: .videoFrame, payload: annexB)
            self.sendPacket(packet)
        }

        connectToMainApp()
        applyConfig(config)
    }

    override func broadcastPaused() {
        sendStatus("Pantalla compartida en pausa")
    }

    override func broadcastResumed() {
        encoder.requestKeyframe()
        sendStatus("Compartiendo pantalla en vivo")
    }

    override func broadcastFinished() {
        encoder.invalidate()
        if let ts = transferSession {
            VTPixelTransferSessionInvalidate(ts)
            transferSession = nil
        }
        pixelBufferPool = nil
        connection?.cancel()
        connection = nil
        isConnected = false
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let srcBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        configLock.lock()
        let activeConfig = config
        configLock.unlock()

        // Limitador de FPS para no saturar el decodificador de la moto ni la RAM
        let now = CFAbsoluteTimeGetCurrent()
        let minInterval = 1.0 / Double(max(8, min(30, activeConfig.fps)))
        if now - lastFrameTimestamp < minInterval * 0.85 {
            return
        }
        lastFrameTimestamp = now

        encoderQueue.async { [weak self] in
            guard let self = self else { return }
            guard let scaled = self.scalePixelBuffer(srcBuffer, config: activeConfig) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            self.encoder.encode(pixelBuffer: scaled, presentationTime: pts)
        }
    }

    // MARK: - Scaling & Margins

    private func scalePixelBuffer(_ source: CVPixelBuffer, config: MirrorHandshakeConfig) -> CVPixelBuffer? {
        let outW = max(64, config.width & ~0x0F)
        let outH = max(64, config.height & ~0x0F)
        guard let dest = dequeuePixelBuffer(width: outW, height: outH) else { return nil }

        // Ruta ultrarrápida con VTPixelTransferSession cuando no hay rotación ni márgenes
        if config.rotation == .deg0 && config.margins.isZero, let ts = transferSession {
            let modeValue: CFString
            switch config.scaleMode {
            case .stretch:
                modeValue = kVTScalingMode_Normal
            case .fill:
                modeValue = kVTScalingMode_CropSourceToCleanAperture
            case .fit:
                modeValue = kVTScalingMode_Letterbox
            }
            VTSessionSetProperty(ts, key: kVTPixelTransferPropertyKey_ScalingMode, value: modeValue)
            let status = VTPixelTransferSessionTransferImage(ts, from: source, to: dest)
            if status == noErr {
                return dest
            }
        }

        // Ruta con CoreImage (soporta rotación, márgenes y los 3 modos exactos)
        let srcImage = CIImage(cvPixelBuffer: source)
        let srcExtent = srcImage.extent
        let mL = CGFloat(max(0, min(outW / 3, config.margins.left)))
        let mR = CGFloat(max(0, min(outW / 3, config.margins.right)))
        let mT = CGFloat(max(0, min(outH / 3, config.margins.top)))
        let mB = CGFloat(max(0, min(outH / 3, config.margins.bottom)))
        let safeRect = CGRect(
            x: mL,
            y: mB,
            width: max(64, CGFloat(outW) - mL - mR),
            height: max(64, CGFloat(outH) - mT - mB)
        )

        var transformed = srcImage.transformed(by: CGAffineTransform(translationX: -srcExtent.minX, y: -srcExtent.minY))
        var curW = srcExtent.width
        var curH = srcExtent.height

        if config.rotation != .deg0 {
            let angle = -CGFloat(config.rotation.rawValue) * .pi / 180.0
            transformed = transformed.transformed(by: CGAffineTransform(rotationAngle: angle))
            let ext = transformed.extent
            transformed = transformed.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            curW = ext.width
            curH = ext.height
        }

        let sx = safeRect.width / max(1, curW)
        let sy = safeRect.height / max(1, curH)
        let scaleX: CGFloat
        let scaleY: CGFloat
        switch config.scaleMode {
        case .stretch:
            scaleX = sx
            scaleY = sy
        case .fill:
            let s = max(sx, sy)
            scaleX = s
            scaleY = s
        case .fit:
            let s = min(sx, sy)
            scaleX = s
            scaleY = s
        }

        transformed = transformed.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let scaledExt = transformed.extent
        let offsetX = safeRect.midX - scaledExt.midX
        let offsetY = safeRect.midY - scaledExt.midY
        transformed = transformed.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let bg = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
        let composited = transformed.cropped(to: safeRect).composited(over: bg)
        ciContext.render(composited, to: dest, bounds: CGRect(x: 0, y: 0, width: outW, height: outH), colorSpace: CGColorSpaceCreateDeviceRGB())
        return dest
    }

    private func dequeuePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            var pool: CVPixelBufferPool?
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess else {
                return nil
            }
            pixelBufferPool = pool
            poolWidth = width
            poolHeight = height
        }
        guard let pool = pixelBufferPool else { return nil }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess else {
            return nil
        }
        return pb
    }

    // MARK: - Loopback TCP Client

    private func connectToMainApp() {
        guard let port = NWEndpoint.Port(rawValue: LoopbackProtocol.port) else { return }
        let conn = NWConnection(host: NWEndpoint.Host(LoopbackProtocol.host), port: port, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.isConnected = true
                self.sendStatus("Compartiendo pantalla en vivo")
                self.encoder.requestKeyframe()
                self.receiveNext(on: conn)
            case .failed, .cancelled:
                self.isConnected = false
                self.reconnectLater()
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
    }

    private func reconnectLater() {
        networkQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, !self.isConnected, self.transferSession != nil else { return }
            self.connectToMainApp()
        }
    }

    private func receiveNext(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                for (type, payload) in self.decoder.append(data) {
                    switch type {
                    case .config:
                        if let decoded = try? JSONDecoder().decode(MirrorHandshakeConfig.self, from: payload) {
                            self.applyConfig(decoded)
                        }
                    case .requestKeyframe:
                        self.encoder.requestKeyframe()
                    default:
                        break
                    }
                }
            }
            if isComplete || error != nil {
                self.isConnected = false
                self.reconnectLater()
                return
            }
            self.receiveNext(on: conn)
        }
    }

    private func applyConfig(_ newConfig: MirrorHandshakeConfig) {
        configLock.lock()
        config = newConfig
        configLock.unlock()

        encoderQueue.async { [weak self] in
            guard let self = self else { return }
            _ = self.encoder.configure(
                width: newConfig.width,
                height: newConfig.height,
                fps: newConfig.fps,
                bitrateBps: newConfig.bitrateBps
            )
            self.encoder.requestKeyframe()
        }
    }

    private func sendPacket(_ packet: Data) {
        guard isConnected, let conn = connection else { return }
        conn.send(content: packet, completion: .contentProcessed { _ in })
    }

    private func sendStatus(_ message: String) {
        sendPacket(LoopbackProtocol.encodeStatus(message))
    }
}
