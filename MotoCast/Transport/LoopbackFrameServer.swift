import Foundation
import Network

/// Servidor TCP loopback (`127.0.0.1:59420`) en la app principal que recibe los
/// frames H.264 Annex-B enviados por la extensión ReplayKit (`MotoCastBroadcast`)
/// y le envía al instante la configuración activa (resolución, escalado, rotación, márgenes).
public final class LoopbackFrameServer: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var isBroadcastConnected = false
    @Published public private(set) var broadcastStatus = "Esperando compartir pantalla..."

    public var onVideoFrame: ((Data) -> Void)?
    public var onLog: ((String) -> Void)?
    public var configProvider: (() -> MirrorHandshakeConfig)?

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private let decoder = LoopbackFrameDecoder()
    private let queue = DispatchQueue(label: "com.kiden450.motocast.loopback", qos: .userInteractive)

    public func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.listener != nil { return }

            guard let port = NWEndpoint.Port(rawValue: LoopbackProtocol.port) else {
                self.onLog?("[Loopback] Puerto inválido \(LoopbackProtocol.port)")
                return
            }

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(LoopbackProtocol.host),
                port: port
            )

            do {
                let listener = try NWListener(using: params)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self = self else { return }
                    switch state {
                    case .ready:
                        self.onLog?("[Loopback] Escuchando en \(LoopbackProtocol.host):\(LoopbackProtocol.port)")
                        DispatchQueue.main.async { self.isListening = true }
                    case .failed(let error):
                        self.onLog?("[Loopback] Error listener: \(error.localizedDescription)")
                        DispatchQueue.main.async { self.isListening = false }
                        self.listener = nil
                    case .cancelled:
                        DispatchQueue.main.async { self.isListening = false }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    self?.handleNewConnection(conn)
                }
                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                self.onLog?("[Loopback] No se pudo iniciar NWListener: \(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.activeConnection?.cancel()
            self.activeConnection = nil
            self.listener?.cancel()
            self.listener = nil
            self.decoder.reset()
            DispatchQueue.main.async {
                self.isListening = false
                self.isBroadcastConnected = false
                self.broadcastStatus = "Detenido"
            }
        }
    }

    public func sendConfigUpdate(_ config: MirrorHandshakeConfig) {
        queue.async { [weak self] in
            guard let self = self,
                  let conn = self.activeConnection,
                  let packet = LoopbackProtocol.encodeConfig(config) else { return }
            conn.send(content: packet, completion: .contentProcessed { _ in })
        }
    }

    public func sendKeyframeRequest() {
        queue.async { [weak self] in
            guard let self = self, let conn = self.activeConnection else { return }
            let packet = LoopbackProtocol.encodeKeyframeRequest()
            conn.send(content: packet, completion: .contentProcessed { _ in })
        }
    }

    private func handleNewConnection(_ conn: NWConnection) {
        activeConnection?.cancel()
        activeConnection = conn
        decoder.reset()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.onLog?("[Loopback] Extensión ReplayKit conectada")
                DispatchQueue.main.async {
                    self.isBroadcastConnected = true
                    self.broadcastStatus = "Compartiendo pantalla en vivo"
                }
                if let cfg = self.configProvider?(),
                   let packet = LoopbackProtocol.encodeConfig(cfg) {
                    conn.send(content: packet, completion: .contentProcessed { _ in })
                    self.onLog?("[Loopback] Config enviada: \(cfg.width)x\(cfg.height) \(cfg.scaleMode.rawValue) rot=\(cfg.rotation.rawValue)°")
                }
                self.receiveNext(on: conn)

            case .failed(let error):
                self.onLog?("[Loopback] Extensión desconectada: \(error.localizedDescription)")
                self.cleanupConnection(conn)

            case .cancelled:
                self.cleanupConnection(conn)

            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receiveNext(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                let messages = self.decoder.append(data)
                for (type, payload) in messages {
                    switch type {
                    case .videoFrame:
                        self.onVideoFrame?(payload)
                    case .status:
                        if let text = String(data: payload, encoding: .utf8) {
                            self.onLog?("[Broadcast] \(text)")
                            DispatchQueue.main.async {
                                self.broadcastStatus = text
                            }
                        }
                    default:
                        break
                    }
                }
            }
            if isComplete || error != nil {
                self.cleanupConnection(conn)
                return
            }
            self.receiveNext(on: conn)
        }
    }

    private func cleanupConnection(_ conn: NWConnection) {
        if activeConnection === conn {
            activeConnection = nil
            decoder.reset()
            DispatchQueue.main.async {
                self.isBroadcastConnected = false
                self.broadcastStatus = "Esperando compartir pantalla..."
            }
        }
    }
}
