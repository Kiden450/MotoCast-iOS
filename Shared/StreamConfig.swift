import Foundation
import CoreGraphics

/// Modo de escalado de la imagen enviada a la pantalla TFT de la moto.
public enum StreamScaleMode: String, Codable, CaseIterable, Identifiable {
    /// Estira la imagen para ocupar toda la pantalla sin franjas negras laterales.
    case stretch
    /// Recorta los bordes sobrantes manteniendo la proporción (sin franjas negras).
    case fill
    /// Ajusta la imagen completa dentro del área (puede mostrar franjas negras).
    case fit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .stretch: return "Estirar (Pantalla completa)"
        case .fill: return "Recortar (Sin franjas)"
        case .fit: return "Ajustar (Original)"
        }
    }

    public var shortName: String {
        switch self {
        case .stretch: return "Estirar"
        case .fill: return "Recortar"
        case .fit: return "Ajustar"
        }
    }
}

/// Rotación de la imagen antes de codificar H.264.
public enum StreamRotation: Int, Codable, CaseIterable, Identifiable {
    case deg0 = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270

    public var id: Int { rawValue }

    public var displayName: String {
        "\(rawValue)°"
    }
}

/// Resolución de salida para el codificador H.264.
public enum ResolutionPreset: String, Codable, CaseIterable, Identifiable {
    case auto
    case r480x640
    case r480x800
    case r600x800
    case r600x1024
    case r800x480
    case r800x384

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Automática (según moto)"
        case .r480x640: return "480 × 640 (Vertical)"
        case .r480x800: return "480 × 800 (Vertical)"
        case .r600x800: return "600 × 800 (Vertical)"
        case .r600x1024: return "600 × 1024 (Vertical HD)"
        case .r800x480: return "800 × 480 (Horizontal)"
        case .r800x384: return "800 × 384 (Panorámica)"
        }
    }

    public var size: CGSize? {
        switch self {
        case .auto: return nil
        case .r480x640: return CGSize(width: 480, height: 640)
        case .r480x800: return CGSize(width: 480, height: 800)
        case .r600x800: return CGSize(width: 600, height: 800)
        case .r600x1024: return CGSize(width: 600, height: 1024)
        case .r800x480: return CGSize(width: 800, height: 480)
        case .r800x384: return CGSize(width: 800, height: 384)
        }
    }
}

/// Estilo de mapa gratuito sin API key para el modo CarPlay.
public enum CarPlayMapStyle: String, Codable, CaseIterable, Identifiable {
    case streetDark
    case streetLight
    case osm
    case topo
    case satellite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .streetDark: return "Callejero Oscuro (Noche)"
        case .streetLight: return "Callejero Claro (ESRI)"
        case .osm: return "OpenStreetMap (Detalle)"
        case .topo: return "Moto / Trail (OpenTopoMap)"
        case .satellite: return "Satélite (ESRI)"
        }
    }

    public var shortName: String {
        switch self {
        case .streetDark: return "Oscuro"
        case .streetLight: return "Claro"
        case .osm: return "OSM"
        case .topo: return "Trail"
        case .satellite: return "Satélite"
        }
    }

    public var isDarkUI: Bool {
        switch self {
        case .streetDark, .satellite:
            return true
        case .streetLight, .osm, .topo:
            return false
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "streetDark"
        switch raw {
        case "dark", "streetDark": self = .streetDark
        case "light", "streetLight": self = .streetLight
        case "osm": self = .osm
        case "topo": self = .topo
        case "satellite": self = .satellite
        default: self = .streetDark
        }
    }
}

/// Márgenes en píxeles por cada borde para evitar que el bisel recorte la imagen.
public struct EdgeMargins: Codable, Equatable {
    public var top: Int = 0
    public var bottom: Int = 0
    public var left: Int = 0
    public var right: Int = 0

    public init(top: Int = 0, bottom: Int = 0, left: Int = 0, right: Int = 0) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public var isZero: Bool {
        top == 0 && bottom == 0 && left == 0 && right == 0
    }
}

/// Configuración compartida entre la app principal y la extensión ReplayKit.
public struct StreamConfig: Codable, Equatable {
    // Geometría y escalado
    public var scaleMode: StreamScaleMode = .stretch
    public var resolutionPreset: ResolutionPreset = .auto
    public var rotation: StreamRotation = .deg0
    public var margins: EdgeMargins = EdgeMargins()

    /// Compensación anamórfica horizontal para corregir texto/mapa achatado
    /// en pantallas TFT verticales como la de la QJMotor SRT 450 RX.
    public var aspectCompensation: Double = 1.0

    // Rendimiento H.264
    public var mirrorFPS: Int = 30
    public var carPlayFPS: Int = 20
    public var bitrateMbps: Double = 4.5
    /// Si se activa, usa H.264 Baseline en lugar de Main (fallback si el TFT muestra artefactos).
    public var useBaselineProfile: Bool = false

    // Opciones de modo CarPlay (sin velocímetro ni RPM)
    public var mapStyle: CarPlayMapStyle = .streetDark
    public var headingUp: Bool = true
    public var showBottomDock: Bool = true
    public var voiceGuidanceEnabled: Bool = true
    public var mapZoom: Int = 15

    // Conexión manual opcional
    public var manualHostIP: String = ""
    public var manualHostPort: String = ""
    public var manualPackageName: String = ""

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case scaleMode, resolutionPreset, rotation, margins, aspectCompensation
        case mirrorFPS, carPlayFPS, bitrateMbps, useBaselineProfile
        case mapStyle, mapTheme
        case headingUp, showBottomDock, voiceGuidanceEnabled, mapZoom
        case manualHostIP, manualHostPort, manualPackageName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scaleMode = (try? c.decode(StreamScaleMode.self, forKey: .scaleMode)) ?? .stretch
        resolutionPreset = (try? c.decode(ResolutionPreset.self, forKey: .resolutionPreset)) ?? .auto
        rotation = (try? c.decode(StreamRotation.self, forKey: .rotation)) ?? .deg0
        margins = (try? c.decode(EdgeMargins.self, forKey: .margins)) ?? EdgeMargins()
        aspectCompensation = (try? c.decode(Double.self, forKey: .aspectCompensation)) ?? 1.0
        mirrorFPS = (try? c.decode(Int.self, forKey: .mirrorFPS)) ?? 30
        carPlayFPS = (try? c.decode(Int.self, forKey: .carPlayFPS)) ?? 20
        bitrateMbps = (try? c.decode(Double.self, forKey: .bitrateMbps)) ?? 4.5
        useBaselineProfile = (try? c.decode(Bool.self, forKey: .useBaselineProfile)) ?? false

        if let style = try? c.decode(CarPlayMapStyle.self, forKey: .mapStyle) {
            mapStyle = style
        } else if let legacy = try? c.decode(CarPlayMapStyle.self, forKey: .mapTheme) {
            mapStyle = legacy
        } else {
            mapStyle = .streetDark
        }

        headingUp = (try? c.decode(Bool.self, forKey: .headingUp)) ?? true
        showBottomDock = (try? c.decode(Bool.self, forKey: .showBottomDock)) ?? true
        voiceGuidanceEnabled = (try? c.decode(Bool.self, forKey: .voiceGuidanceEnabled)) ?? true
        mapZoom = (try? c.decode(Int.self, forKey: .mapZoom)) ?? 15
        manualHostIP = (try? c.decode(String.self, forKey: .manualHostIP)) ?? ""
        manualHostPort = (try? c.decode(String.self, forKey: .manualHostPort)) ?? ""
        manualPackageName = (try? c.decode(String.self, forKey: .manualPackageName)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scaleMode, forKey: .scaleMode)
        try c.encode(resolutionPreset, forKey: .resolutionPreset)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(margins, forKey: .margins)
        try c.encode(aspectCompensation, forKey: .aspectCompensation)
        try c.encode(mirrorFPS, forKey: .mirrorFPS)
        try c.encode(carPlayFPS, forKey: .carPlayFPS)
        try c.encode(bitrateMbps, forKey: .bitrateMbps)
        try c.encode(useBaselineProfile, forKey: .useBaselineProfile)
        try c.encode(mapStyle, forKey: .mapStyle)
        try c.encode(headingUp, forKey: .headingUp)
        try c.encode(showBottomDock, forKey: .showBottomDock)
        try c.encode(voiceGuidanceEnabled, forKey: .voiceGuidanceEnabled)
        try c.encode(mapZoom, forKey: .mapZoom)
        try c.encode(manualHostIP, forKey: .manualHostIP)
        try c.encode(manualHostPort, forKey: .manualHostPort)
        try c.encode(manualPackageName, forKey: .manualPackageName)
    }

    /// Calcula las dimensiones pares/múltiplo de 16 efectivas para el codificador.
    public func effectiveCanvasSize(negotiatedWidth: Int, negotiatedHeight: Int) -> (width: Int, height: Int) {
        let base: CGSize
        if let preset = resolutionPreset.size {
            base = preset
        } else if negotiatedWidth >= 64 && negotiatedHeight >= 64 {
            base = CGSize(width: negotiatedWidth, height: negotiatedHeight)
        } else {
            // Valor por defecto seguro para TFT QJMotor vertical si aún no negoció
            base = CGSize(width: 480, height: 640)
        }
        let w = max(64, Int(base.width) & ~0x0F)
        let h = max(64, Int(base.height) & ~0x0F)
        return (w, h)
    }

    private static let defaultsKey = "com.kiden450.motocast.streamConfig.v1"

    public static func load() -> StreamConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(StreamConfig.self, from: data) else {
            return StreamConfig()
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// Mensaje JSON enviado desde la app principal hacia la extensión ReplayKit por loopback.
public struct MirrorHandshakeConfig: Codable, Equatable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateBps: Int
    public var scaleMode: StreamScaleMode
    public var rotation: StreamRotation
    public var margins: EdgeMargins
    public var useBaselineProfile: Bool

    public init(
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        scaleMode: StreamScaleMode,
        rotation: StreamRotation,
        margins: EdgeMargins,
        useBaselineProfile: Bool = false
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.scaleMode = scaleMode
        self.rotation = rotation
        self.margins = margins
        self.useBaselineProfile = useBaselineProfile
    }
}
