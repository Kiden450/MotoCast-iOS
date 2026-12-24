import ReplayKit
import Darwin
import VideoToolbox
import CoreImage
import CoreVideo
import CoreMedia

/// Extensión ReplayKit ligera (<25 MB RAM) que usa sockets BSD POSIX directos
/// (`127.0.0.1:59420`) para conectar de forma fiable con MotoCast incluso en redes
/// Wi-Fi de moto sin internet.
///
/// Incluye:
/// - Control de backpressure (`isEncoding`) para no saturar el pool de memoria.
/// - Refresco automático cada 250 ms del último frame cuando la pantalla está quieta.
/// - Telemetría de estado detallada hacia Diagnóstico.
final class SampleHandler: RPBroadcastSampleHandler {
    private let networkQueue = DispatchQueue(label: "com.kiden450.motocast.broadcast.net", qos: .userInteractive)
    private let encoderQueue = DispatchQueue(label: "com.kiden450.motocast.broadcast.enc", qos: .userInteractive)

    private let stateLock = NSLock()
    private let sendLock = NSLock()
    private var socketFD: Int32 = -1
    private var isActive = false
    private var isConnecting = false
    private var isEncoding = false

    private let decoder = LoopbackFrameDecoder()
    private let encoder = HardwareH264Encoder()
    private var transferSession: VTPixelTransferSession?
    private var nv12Pool: CVPixelBufferPool?
    private var bgraPool: CVPixelBufferPool?
    private var nv12PoolWidth = 0
    private var nv12PoolHeight = 0
    private var bgraPoolWidth = 0
    private var bgraPoolHeight = 0
    private var latestScaledBuffer: CVPixelBuffer?
    private var repeatTimer: DispatchSourceTimer?

    private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    private var config = MirrorHandshakeConfig(
        width: 480,
        height: 800,
        fps: 30,
        bitrateBps: 4_500_000,
        scaleMode: .stretch,
        rotation: .deg0,
        margins: EdgeMargins(),
        useBaselineProfile: false
    )

    private var lastFrameTimestamp: CFTimeInterval = 0
    private var rawFramesSeen = 0
    private var droppedBusyFrames = 0
    private var encodedFramesSent = 0
    private var lastSentTime: CFTimeInterval = 0
    private var statsWindowStart: CFTimeInterval = 0
    private var statsWindowFrames = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        stateLock.lock()
        isActive = true
        rawFramesSeen = 0
        droppedBusyFrames = 0
        encodedFramesSent = 0
        lastSentTime = 0
        statsWindowStart = CFAbsoluteTimeGetCurrent()
        statsWindowFrames = 0
        stateLock.unlock()

        let tsStatus = VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transferSession)

        encoder.onEncodedFrame = { [weak self] annexB, isKey in
            guard let self = self else { return }
            let packet = LoopbackProtocol.encode(type: .videoFrame, payload: annexB)
            let ok = self.sendPacket(packet)
            if ok {
                let now = CFAbsoluteTimeGetCurrent()
                self.stateLock.lock()
                self.encodedFramesSent += 1
                let count = self.encodedFramesSent
                self.lastSentTime = now
                self.statsWindowFrames += 1
                let elapsed = now - self.statsWindowStart
                var statsMessage: String?
                if count == 1 {
                    statsMessage = "Frame H.264 #1 enviado (\(annexB.count) B, IDR=\(isKey))"
                } else if count % 90 == 0 && elapsed > 0.1 {
                    let fps = Double(self.statsWindowFrames) / elapsed
                    let avgKB = Double(self.encoder.averageFrameBytes) / 1024.0
                    let drops = self.droppedBusyFrames
                    self.statsWindowStart = now
                    self.statsWindowFrames = 0
                    statsMessage = String(format: "%.0f fps · avg %.1f KB · enc %.1f ms · drops %d", fps, avgKB, self.encoder.recentEncodeMs, drops)
                }
                self.stateLock.unlock()
                if let msg = statsMessage {
                    self.sendStatus(msg)
                }
            }
        }
        encoder.onInvalidated = { [weak self] status in
            self?.sendStatus("VideoToolbox invalidado: status=\(status)")
        }

        applyConfig(config)
        connectLoop()
        startRepeatTimer()

        if tsStatus != noErr {
            sendStatus("Aviso VTPixelTransferSessionCreate=\(tsStatus)")
        }
    }

    override func broadcastPaused() {
        sendStatus("Pantalla compartida en pausa")
    }

    override func broadcastResumed() {
        encoder.requestKeyframe()
        sendStatus("Compartiendo pantalla en vivo")
    }

    override func broadcastFinished() {
        stateLock.lock()
        isActive = false
        let fd = socketFD
        socketFD = -1
        latestScaledBuffer = nil
        stateLock.unlock()

        repeatTimer?.cancel()
        repeatTimer = nil

        encoder.invalidate()
        if let ts = transferSession {
            VTPixelTransferSessionInvalidate(ts)
            transferSession = nil
        }
        nv12Pool = nil
        bgraPool = nil

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let srcBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        stateLock.lock()
        guard isActive else {
            stateLock.unlock()
            return
        }
        let activeConfig = config
        rawFramesSeen += 1
        let seen = rawFramesSeen
        let busy = isEncoding
        if busy {
            droppedBusyFrames += 1
            stateLock.unlock()
            return
        }
        isEncoding = true
        stateLock.unlock()

        let now = CFAbsoluteTimeGetCurrent()
        let minInterval = 1.0 / Double(max(10, min(30, activeConfig.fps)))
        if seen > 1 && now - lastFrameTimestamp < minInterval * 0.98 {
            stateLock.lock()
            isEncoding = false
            stateLock.unlock()
            return
        }
        lastFrameTimestamp = now

        if seen == 1 {
            let srcW = CVPixelBufferGetWidth(srcBuffer)
            let srcH = CVPixelBufferGetHeight(srcBuffer)
            sendStatus("Primer frame ReplayKit (\(srcW)x\(srcH))")
        }

        encoderQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                self.isEncoding = false
                self.stateLock.unlock()
            }

            if !self.encoder.isConfigured {
                let ok = self.encoder.configure(
                    width: activeConfig.width,
                    height: activeConfig.height,
                    fps: activeConfig.fps,
                    bitrateBps: activeConfig.bitrateBps,
                    useBaselineProfile: activeConfig.useBaselineProfile
                )
                if !ok {
                    self.sendStatus("Error configurando VideoToolbox \(activeConfig.width)x\(activeConfig.height)")
                    return
                }
            }

            guard let scaled = self.scalePixelBuffer(srcBuffer, config: activeConfig) else {
                self.sendStatus("Error escalando frame")
                return
            }

            self.stateLock.lock()
            self.latestScaledBuffer = scaled
            self.stateLock.unlock()

            // presentationTime: nil usa PTS monótono idéntico al modo CarPlay (compatible con QJMotor)
            let status = self.encoder.encode(pixelBuffer: scaled, presentationTime: nil)
            if status != noErr {
                self.sendStatus("Error encode VideoToolbox: status=\(status)")
            }
        }
    }

    // MARK: - Static Screen Refresh Timer

    private func startRepeatTimer() {
        repeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: encoderQueue)
        timer.schedule(deadline: .now() + 0.55, repeating: 0.50, leeway: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let active = self.isActive
            let connected = (self.socketFD >= 0)
            let busy = self.isEncoding
            let sinceLast = CFAbsoluteTimeGetCurrent() - self.lastSentTime
            let cached = self.latestScaledBuffer
            self.stateLock.unlock()

            guard active, connected, !busy, sinceLast >= 0.45, let pb = cached else { return }
            let status = self.encoder.encode(pixelBuffer: pb, presentationTime: nil)
            if status != noErr && status != kVTInvalidSessionErr {
                self.sendStatus("Aviso refresh estático: status=\(status)")
            }
        }
        repeatTimer = timer
        timer.resume()
    }

    // MARK: - Scaling & Margins

    private func scalePixelBuffer(_ source: CVPixelBuffer, config: MirrorHandshakeConfig) -> CVPixelBuffer? {
        let outW = max(64, config.width & ~0x0F)
        let outH = max(64, config.height & ~0x0F)

        // Ruta ultrarrápida en NV12 nativo (62% menos ancho de banda, sin doble conversión BGRA)
        if config.rotation == .deg0 && config.margins.isZero,
           let ts = transferSession,
           let nv12Dest = dequeuePixelBuffer(width: outW, height: outH, nv12: true) {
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
            let status = VTPixelTransferSessionTransferImage(ts, from: source, to: nv12Dest)
            if status == noErr {
                return nv12Dest
            }
        }

        // Ruta CoreImage (solo si hay rotación o márgenes activos)
        guard let dest = dequeuePixelBuffer(width: outW, height: outH, nv12: false) else { return nil }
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

    private func dequeuePixelBuffer(width: Int, height: Int, nv12: Bool) -> CVPixelBuffer? {
        let pixelFormat: OSType = nv12 ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_32BGRA
        if nv12 {
            if nv12Pool == nil || nv12PoolWidth != width || nv12PoolHeight != height {
                nv12Pool = createPool(width: width, height: height, pixelFormat: pixelFormat)
                nv12PoolWidth = width
                nv12PoolHeight = height
            }
            guard let pool = nv12Pool else { return nil }
            var pb: CVPixelBuffer?
            return CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess ? pb : nil
        } else {
            if bgraPool == nil || bgraPoolWidth != width || bgraPoolHeight != height {
                bgraPool = createPool(width: width, height: height, pixelFormat: pixelFormat)
                bgraPoolWidth = width
                bgraPoolHeight = height
            }
            guard let pool = bgraPool else { return nil }
            var pb: CVPixelBuffer?
            return CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess ? pb : nil
        }
    }

    private func createPool(width: Int, height: Int, pixelFormat: OSType) -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess else {
            return nil
        }
        return pool
    }

    // MARK: - POSIX Loopback TCP Client

    private func connectLoop() {
        stateLock.lock()
        if isConnecting || !isActive {
            stateLock.unlock()
            return
        }
        isConnecting = true
        stateLock.unlock()

        networkQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                self.isConnecting = false
                self.stateLock.unlock()
            }

            while true {
                self.stateLock.lock()
                let active = self.isActive
                self.stateLock.unlock()
                guard active else { return }

                let fd = POSIXLoopbackSocket.connectClient(port: LoopbackProtocol.port)
                if fd >= 0 {
                    self.stateLock.lock()
                    self.socketFD = fd
                    self.stateLock.unlock()
                    self.decoder.reset()
                    self.encoder.requestKeyframe()
                    self.sendStatus("Extensión iniciada y conectada por POSIX TCP")
                    self.receiveLoop(fd: fd)
                } else {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    private func receiveLoop(fd: Int32) {
        var recvBuf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = recvBuf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                break
            }
            let chunk = Data(bytes: recvBuf, count: n)
            for (type, payload) in decoder.append(chunk) {
                switch type {
                case .config:
                    if let decoded = try? JSONDecoder().decode(MirrorHandshakeConfig.self, from: payload) {
                        applyConfig(decoded)
                        sendStatus("Config aplicada \(decoded.width)x\(decoded.height) \(decoded.scaleMode.rawValue)")
                    }
                case .requestKeyframe:
                    encoder.requestKeyframe()
                default:
                    break
                }
            }
        }

        Darwin.close(fd)
        stateLock.lock()
        if socketFD == fd { socketFD = -1 }
        stateLock.unlock()
        Thread.sleep(forTimeInterval: 0.4)
    }

    private func applyConfig(_ newConfig: MirrorHandshakeConfig) {
        stateLock.lock()
        config = newConfig
        stateLock.unlock()

        encoderQueue.async { [weak self] in
            guard let self = self else { return }
            _ = self.encoder.configure(
                width: newConfig.width,
                height: newConfig.height,
                fps: newConfig.fps,
                bitrateBps: newConfig.bitrateBps,
                useBaselineProfile: newConfig.useBaselineProfile
            )
            self.encoder.requestKeyframe()
        }
    }

    @discardableResult
    private func sendPacket(_ packet: Data) -> Bool {
        stateLock.lock()
        let fd = socketFD
        stateLock.unlock()
        guard fd >= 0 else { return false }

        sendLock.lock()
        let ok = POSIXLoopbackSocket.sendAll(fd: fd, data: packet)
        sendLock.unlock()
        return ok
    }

    private func sendStatus(_ message: String) {
        _ = sendPacket(LoopbackProtocol.encodeStatus(message))
    }
}
