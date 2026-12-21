import Foundation
import Network
import Darwin

public struct DiscoveredBike: Identifiable, Equatable {
    public let id: String
    public let ip: String
    public let port: String
    public let packageName: String
    public let source: String // "mDNS", "Sondeo TCP", "Manual"

    public init(ip: String, port: String, packageName: String, source: String) {
        self.id = "\(ip):\(port)"
        self.ip = ip
        self.port = port
        self.packageName = packageName.isEmpty ? "com.cfmoto.cfmotointernational" : packageName
        self.source = source
    }
}

/// Descubre motos EasyConn/CarbitLink usando mDNS nativo de iOS (`_EasyConn._tcp.`)
/// y, si la moto no se anuncia sola, realiza un sondeo TCP en la puerta de enlace `.1`
/// de la red Wi-Fi (`en0`) en los puertos habituales de EasyConn.
public final class EasyConnDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published public private(set) var isSearching = false
    @Published public private(set) var statusText = "Listo para buscar"
    @Published public private(set) var bikes: [DiscoveredBike] = []

    public var onLog: ((String) -> Void)?

    private var browser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var fallbackTimer: DispatchWorkItem?
    private var probeConnections: [NWConnection] = []
    private var searchGeneration = 0
    private let probeQueue = DispatchQueue(label: "com.kiden450.motocast.discovery")

    // Puertos EasyConn habituales (se omiten 10920-10922 porque son servidores inversos en el móvil)
    private static let fallbackPorts: [UInt16] = [
        10930, 10925, 10915, 10916, 10917, 10918, 10919,
        10923, 10924, 10926, 10927, 10928, 10929,
        10931, 10932, 10933, 10934, 10935
    ]

    public func startDiscovery() {
        stopDiscovery()
        searchGeneration += 1
        let gen = searchGeneration

        DispatchQueue.main.async {
            self.bikes.removeAll()
            self.isSearching = true
            self.statusText = "Buscando moto por mDNS (_EasyConn._tcp)..."
        }
        log("Iniciando búsqueda mDNS _EasyConn._tcp.")

        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.includesPeerToPeer = true
        self.browser = browser
        browser.searchForServices(ofType: "_EasyConn._tcp.", inDomain: "local.")

        // Si en 4 segundos no responde mDNS, probar gateway .1 en puertos EasyConn
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.searchGeneration == gen, self.bikes.isEmpty else { return }
            self.runFallbackPortSweep(generation: gen)
        }
        self.fallbackTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    public func stopDiscovery() {
        searchGeneration += 1
        fallbackTimer?.cancel()
        fallbackTimer = nil

        browser?.stop()
        browser = nil

        for service in resolvingServices {
            service.stop()
        }
        resolvingServices.removeAll()

        probeQueue.async { [weak self] in
            guard let self = self else { return }
            for conn in self.probeConnections {
                conn.cancel()
            }
            self.probeConnections.removeAll()
        }

        DispatchQueue.main.async {
            self.isSearching = false
        }
    }

    public static func localWiFiIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            guard addrFamily == UInt8(AF_INET) else { continue }

            let name = String(cString: interface.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                interface.ifa_addr,
                socklen_t(interface.ifa_addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            let ip = String(cString: hostname)
            if name == "en0" {
                address = ip
                break
            } else if name.hasPrefix("en") || name.hasPrefix("p2p") || name.hasPrefix("bridge") {
                fallbackIP = ip
            }
        }
        return address ?? fallbackIP
    }

    public static func deriveGatewayIP(from localIP: String) -> String? {
        let parts = localIP.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2]).1"
    }

    // MARK: - NetServiceBrowserDelegate

    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        log("mDNS encontró servicio: \(service.name) (\(service.type))")
        service.delegate = self
        resolvingServices.append(service)
        service.resolve(withTimeout: 5.0)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        log("mDNS error: \(errorDict)")
        DispatchQueue.main.async {
            self.statusText = "mDNS no disponible, usando sondeo directo..."
        }
        let gen = searchGeneration
        runFallbackPortSweep(generation: gen)
    }

    // MARK: - NetServiceDelegate

    public func netServiceDidResolveAddress(_ sender: NetService) {
        let port = sender.port
        var ipv4: String?
        if let addresses = sender.addresses {
            for addrData in addresses {
                if let ip = Self.extractIPv4(from: addrData) {
                    ipv4 = ip
                    break
                }
            }
        }

        var txtPkg = "com.cfmoto.cfmotointernational"
        if let txtData = sender.txtRecordData() {
            let dict = NetService.dictionary(fromTXTRecord: txtData)
            if let ipData = dict["ip"], let ipStr = String(data: ipData, encoding: .utf8), !ipStr.isEmpty {
                ipv4 = ipStr
            }
            if let pkgData = dict["packagename"], let pkgStr = String(data: pkgData, encoding: .utf8), !pkgStr.isEmpty {
                txtPkg = pkgStr
            }
        }

        guard let resolvedIP = ipv4, port > 0 else {
            log("mDNS resolvió \(sender.name) sin IPv4/puerto válido")
            return
        }

        let bike = DiscoveredBike(ip: resolvedIP, port: String(port), packageName: txtPkg, source: "mDNS")
        log("Moto resuelta por mDNS: \(bike.ip):\(bike.port) pkg=\(bike.packageName)")
        addBike(bike)
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        log("No se pudo resolver servicio mDNS \(sender.name): \(errorDict)")
    }

    // MARK: - Fallback TCP Sweep

    private func runFallbackPortSweep(generation: Int) {
        guard let localIP = Self.localWiFiIPv4(),
              let gateway = Self.deriveGatewayIP(from: localIP) else {
            log("Sondeo omitido: no se detectó IP local Wi-Fi (en0).")
            DispatchQueue.main.async {
                if self.searchGeneration == generation {
                    self.isSearching = false
                    self.statusText = "No conectado al Wi-Fi de la moto. Conéctate e inténtalo de nuevo."
                }
            }
            return
        }

        DispatchQueue.main.async {
            if self.searchGeneration == generation {
                self.statusText = "Probando \(gateway) (puertos EasyConn)..."
            }
        }
        log("Sin respuesta mDNS. IP local=\(localIP), sondeando gateway \(gateway)...")

        var candidates = [gateway]
        if gateway != "192.168.49.1" {
            // Algunas motos Wi-Fi Direct siempre responden aquí
            candidates.append("192.168.49.1")
        }

        let group = DispatchGroup()
        for host in candidates {
            for portNum in Self.fallbackPorts {
                group.enter()
                probeQueue.async { [weak self] in
                    guard let self = self, self.searchGeneration == generation else {
                        group.leave()
                        return
                    }
                    guard let nwPort = NWEndpoint.Port(rawValue: portNum) else {
                        group.leave()
                        return
                    }
                    let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
                    self.probeConnections.append(conn)
                    var finished = false
                    let finishOnce = {
                        if !finished {
                            finished = true
                            conn.cancel()
                            group.leave()
                        }
                    }

                    conn.stateUpdateHandler = { [weak self] state in
                        guard let self = self, self.searchGeneration == generation else {
                            finishOnce()
                            return
                        }
                        switch state {
                        case .ready:
                            let bike = DiscoveredBike(
                                ip: host,
                                port: String(portNum),
                                packageName: "com.cfmoto.cfmotointernational",
                                source: "Sondeo TCP"
                            )
                            self.log("Puerto EasyConn abierto en \(host):\(portNum)")
                            self.addBike(bike)
                            finishOnce()
                        case .failed, .cancelled:
                            finishOnce()
                        default:
                            break
                        }
                    }
                    conn.start(queue: self.probeQueue)
                    self.probeQueue.asyncAfter(deadline: .now() + 1.4) {
                        finishOnce()
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self, self.searchGeneration == generation else { return }
            self.isSearching = false
            if self.bikes.isEmpty {
                self.statusText = "No se encontró ninguna moto. Verifica el Wi-Fi o usa IP manual."
            } else {
                self.statusText = "Encontrada: \(self.bikes.count) opción(es)"
            }
        }
    }

    private func addBike(_ bike: DiscoveredBike) {
        DispatchQueue.main.async {
            if !self.bikes.contains(where: { $0.id == bike.id }) {
                self.bikes.append(bike)
            }
            self.statusText = "Moto detectada: \(bike.ip):\(bike.port) (\(bike.source))"
        }
    }

    private func log(_ msg: String) {
        onLog?("[Discovery] \(msg)")
    }

    private static func extractIPv4(from data: Data) -> String? {
        data.withUnsafeBytes { rawBuffer -> String? in
            guard let base = rawBuffer.baseAddress else { return nil }
            let sa = base.assumingMemoryBound(to: sockaddr.self)
            guard sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let res = getnameinfo(
                sa,
                socklen_t(data.count),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            return res == 0 ? String(cString: hostname) : nil
        }
    }
}
