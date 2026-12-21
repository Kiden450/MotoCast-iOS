import Foundation
import Darwin

/// Protocolo binario ligero sobre TCP loopback (`127.0.0.1:59420`) entre
/// MotoCastBroadcast (extensión ReplayKit) y la app principal MotoCast.
///
/// Formato de trama:
/// [1 byte: tipo de mensaje][4 bytes BE: longitud de payload][payload bytes]
///
/// Usa sockets BSD POSIX directos para evitar los bloqueos de `Network.framework`
/// en redes Wi-Fi de moto sin acceso a internet.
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

/// Utilidades POSIX BSD socket compartidas entre app principal y extensión ReplayKit.
public enum POSIXLoopbackSocket {
    public static func makeSockAddr(host: String = LoopbackProtocol.host, port: UInt16 = LoopbackProtocol.port) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr(host))
        return addr
    }

    public static func configureCommonOptions(fd: Int32) {
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size)
        _ = Darwin.setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, size)

        var sndBuf: Int32 = 256 * 1024
        var rcvBuf: Int32 = 256 * 1024
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndBuf, size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, size)
    }

    public static func createListener(port: UInt16 = LoopbackProtocol.port) -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size)

        var addr = makeSockAddr(port: port)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            Darwin.close(fd)
            return -1
        }
        guard Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    public static func connectClient(port: UInt16 = LoopbackProtocol.port) -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        configureCommonOptions(fd: fd)

        var addr = makeSockAddr(port: port)
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard res == 0 else {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    public static func sendAll(fd: Int32, data: Data) -> Bool {
        guard fd >= 0, !data.isEmpty else { return false }
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var totalSent = 0
            let totalBytes = rawBuffer.count
            while totalSent < totalBytes {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), totalBytes - totalSent, 0)
                if sent <= 0 {
                    if sent < 0 && errno == EINTR {
                        continue
                    }
                    return false
                }
                totalSent += sent
            }
            return true
        }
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

        if buffer.isEmpty {
            buffer = Data()
        }

        return messages
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}
