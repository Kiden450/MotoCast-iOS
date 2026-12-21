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

/// Tema visual del mapa en modo CarPlay.
public enum CarPlayMapTheme: String, Codable, CaseIterable, Identifiable {
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: return "Oscuro (CartoDB Dark)"
        case .light: return "Claro (CartoDB Voyager)"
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
    /// 1.0 = sin compensación, >1.0 = ensancha el contenido horizontalmente,
    /// <1.0 = estrecha el contenido horizontalmente.
    public var aspectCompensation: Double = 1.0

    // Rendimiento H.264
    public var mirrorFPS: Int = 24
    public var carPlayFPS: Int = 15
    public var bitrateMbps: Double = 2.0

    // Opciones de modo CarPlay (sin velocímetro ni RPM)
    public var mapTheme: CarPlayMapTheme = .dark
    public var headingUp: Bool = true
    public var showBottomDock: Bool = true
    public var voiceGuidanceEnabled: Bool = true
    public var mapZoom: Int = 16

    // Conexión manual opcional
    public var manualHostIP: String = ""
    public var manualHostPort: String = ""
    public var manualPackageName: String = ""

    public init() {}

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

    public init(
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        scaleMode: StreamScaleMode,
        rotation: StreamRotation,
        margins: EdgeMargins
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.scaleMode = scaleMode
        self.rotation = rotation
        self.margins = margins
    }
}
