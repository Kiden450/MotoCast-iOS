import Foundation
import Darwin

/// Servidor TCP loopback (`127.0.0.1:59420`) basado en sockets BSD POSIX.
/// Recibe los frames H.264 Annex-B desde `MotoCastBroadcast` y envía la configuración
/// activa sin depender del path-satisfaction de `Network.framework`.
public final class LoopbackFrameServer: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var isBroadcastConnected = false
    @Published public private(set) var broadcastStatus = "Esperando compartir pantalla..."
    @Published public private(set) var mirrorFramesReceived: Int = 0

    public var onVideoFrame: ((Data) -> Void)?
    public var onLog: ((String) -> Void)?
    public var configProvider: (() -> MirrorHandshakeConfig)?

    private let stateLock = NSLock()
    private let sendLock = NSLock()
    private var serverFD: Int32 = -1
    private var clientFD: Int32 = -1
    private var running = false
    private let decoder = LoopbackFrameDecoder()
    private let acceptQueue = DispatchQueue(label: "com.kiden450.motocast.loopback.accept", qos: .userInteractive)

    public func start() {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        running = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop()
        }
    }

    public func stop() {
        stateLock.lock()
        running = false
        let sfd = serverFD
        let cfd = clientFD
        serverFD = -1
        clientFD = -1
        stateLock.unlock()

        if cfd >= 0 {
            Darwin.shutdown(cfd, SHUT_RDWR)
            Darwin.close(cfd)
        }
        if sfd >= 0 {
            Darwin.shutdown(sfd, SHUT_RDWR)
            Darwin.close(sfd)
        }

        DispatchQueue.main.async {
            self.isListening = false
            self.isBroadcastConnected = false
            self.broadcastStatus = "Detenido"
        }
    }

    public func sendConfigUpdate(_ config: MirrorHandshakeConfig) {
        guard let packet = LoopbackProtocol.encodeConfig(config) else { return }
        _ = sendPacket(packet)
    }

    public func sendKeyframeRequest() {
        let packet = LoopbackProtocol.encodeKeyframeRequest()
        _ = sendPacket(packet)
    }

    private func sendPacket(_ packet: Data) -> Bool {
        stateLock.lock()
        let fd = clientFD
        stateLock.unlock()
        guard fd >= 0 else { return false }

        sendLock.lock()
        let ok = POSIXLoopbackSocket.sendAll(fd: fd, data: packet)
        sendLock.unlock()
        return ok
    }

    private func runAcceptLoop() {
        let sfd = POSIXLoopbackSocket.createListener(port: LoopbackProtocol.port)
        guard sfd >= 0 else {
            let errCode = errno
            onLog?("[Loopback] Error POSIX bind/listen en \(LoopbackProtocol.port): errno=\(errCode)")
            stateLock.lock()
            running = false
            stateLock.unlock()
            DispatchQueue.main.async { self.isListening = false }
            return
        }

        stateLock.lock()
        serverFD = sfd
        stateLock.unlock()

        onLog?("[Loopback] Escuchando (POSIX TCP) en \(LoopbackProtocol.host):\(LoopbackProtocol.port)")
        DispatchQueue.main.async {
            self.isListening = true
        }

        while true {
            stateLock.lock()
            let stillRunning = running
            stateLock.unlock()
            guard stillRunning else { break }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(sfd, sa, &clientLen)
                }
            }

            if cfd < 0 {
                if errno == EINTR { continue }
                break
            }

            POSIXLoopbackSocket.configureCommonOptions(fd: cfd)
            handleClient(fd: cfd)
        }

        stateLock.lock()
        if serverFD == sfd { serverFD = -1 }
        running = false
        stateLock.unlock()
        Darwin.close(sfd)
        DispatchQueue.main.async {
            self.isListening = false
        }
    }

    private func handleClient(fd: Int32) {
        stateLock.lock()
        let previousFD = clientFD
        clientFD = fd
        stateLock.unlock()

        if previousFD >= 0 {
            Darwin.shutdown(previousFD, SHUT_RDWR)
            Darwin.close(previousFD)
        }

        decoder.reset()
        onLog?("[Loopback] Extensión ReplayKit conectada (POSIX fd=\(fd))")
        DispatchQueue.main.async {
            self.isBroadcastConnected = true
            self.mirrorFramesReceived = 0
            self.broadcastStatus = "Extensión conectada"
        }

        if let cfg = configProvider?(), let packet = LoopbackProtocol.encodeConfig(cfg) {
            _ = sendPacket(packet)
            onLog?("[Loopback] Config enviada: \(cfg.width)x\(cfg.height) \(cfg.scaleMode.rawValue) fps=\(cfg.fps) rot=\(cfg.rotation.rawValue)°")
        }

        var localFrames = 0
        var recvBuf = [UInt8](repeating: 0, count: 64 * 1024)

        while true {
            let n = recvBuf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, 0)
            }

            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                onLog?("[Loopback] Conexión ReplayKit cerrada (n=\(n), errno=\(errno))")
                break
            }

            let chunk = Data(bytes: recvBuf, count: n)
            let messages = decoder.append(chunk)
            for (type, payload) in messages {
                switch type {
                case .videoFrame:
                    localFrames += 1
                    if localFrames == 1 {
                        onLog?("[Loopback] ¡Primer frame H.264 recibido desde ReplayKit! (\(payload.count) B)")
                    }
                    if localFrames == 1 || localFrames % 30 == 0 {
                        let count = localFrames
                        DispatchQueue.main.async {
                            self.mirrorFramesReceived = count
                            self.broadcastStatus = "Compartiendo en vivo (\(count) frames)"
                        }
                    }
                    onVideoFrame?(payload)

                case .status:
                    if let text = String(data: payload, encoding: .utf8) {
                        onLog?("[Broadcast] \(text)")
                        DispatchQueue.main.async {
                            self.broadcastStatus = text
                        }
                    }

                default:
                    break
                }
            }
        }

        Darwin.close(fd)
        stateLock.lock()
        let wasActive = (clientFD == fd)
        if wasActive { clientFD = -1 }
        stateLock.unlock()

        if wasActive {
            decoder.reset()
            DispatchQueue.main.async {
                self.isBroadcastConnected = false
                self.broadcastStatus = "Esperando compartir pantalla..."
            }
        }
    }
}
