import Foundation

/// Protocolo binario ligero sobre TCP loopback (127.0.0.1:59420) entre
/// MotoCastBroadcast (extensión ReplayKit) y la app principal MotoCast.
///
/// Formato de trama:
/// [1 byte: tipo de mensaje][4 bytes BE: longitud de payload][payload bytes]
///
/// Sin App Groups necesarios: funciona siempre en AltStore Classic / SideStore.
public enum LoopbackProtocol {
    public static let host: String = "127.0.0.1"
    public static let port: UInt16 = 59420

    public enum MessageType: UInt8 {
        /// App -> Extensión: configuración JSON (MirrorHandshakeConfig)
        case config = 0x01
        /// Extensión -> App: unidad de acceso H.264 Annex-B lista para RideDaemon
        case videoFrame = 0x02
        /// App -> Extensión: solicita un keyframe IDR inmediato (p.ej. tras MediaCtrlChk 112)
        case requestKeyframe = 0x03
        /// Extensión -> App: estado/diagnóstico UTF-8
        case status = 0x04
    }

    public static let headerSize = 5

    public static func encode(type: MessageType, payload: Data) -> Data {
        var data = Data(capacity: headerSize + payload.count)
        data.append(type.rawValue)
        var lengthBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    public static func encodeConfig(_ config: MirrorHandshakeConfig) -> Data? {
        guard let json = try? JSONEncoder().encode(config) else { return nil }
        return encode(type: .config, payload: json)
    }

    public static func encodeStatus(_ text: String) -> Data {
        encode(type: .status, payload: Data(text.utf8))
    }

    public static func encodeKeyframeRequest() -> Data {
        encode(type: .requestKeyframe, payload: Data())
    }
}

/// Acumulador de bytes para decodificar tramas TCP fragmentadas o concatenadas.
public final class LoopbackFrameDecoder {
    private var buffer = Data()

    public init() {}

    public func append(_ chunk: Data) -> [(LoopbackProtocol.MessageType, Data)] {
        buffer.append(chunk)
        var messages: [(LoopbackProtocol.MessageType, Data)] = []

        while buffer.count >= LoopbackProtocol.headerSize {
            let start = buffer.startIndex
            let typeByte = buffer[start]
            let b0 = UInt32(buffer[start + 1]) << 24
            let b1 = UInt32(buffer[start + 2]) << 16
            let b2 = UInt32(buffer[start + 3]) << 8
            let b3 = UInt32(buffer[start + 4])
            let payloadLen = Int(b0 | b1 | b2 | b3)

            // Protección ante corrupción de longitud (> 8 MB)
            if payloadLen < 0 || payloadLen > 8 * 1024 * 1024 {
                buffer.removeAll(keepingCapacity: true)
                break
            }

            let totalLen = LoopbackProtocol.headerSize + payloadLen
            guard buffer.count >= totalLen else {
                break
            }

            let payloadStart = start + LoopbackProtocol.headerSize
            let payloadEnd = payloadStart + payloadLen
            let payload = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeSubrange(start..<payloadEnd)

            if let msgType = LoopbackProtocol.MessageType(rawValue: typeByte) {
                messages.append((msgType, payload))
            }
        }

        // Compactar ocasionalmente si creció demasiado
        if buffer.isEmpty && buffer.capacity > 512 * 1024 {
            buffer = Data()
        }

        return messages
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}
