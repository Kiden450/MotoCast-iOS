import Foundation
import CoreVideo
import VideoToolbox

public enum ActiveEncoderKind: String {
    case idle = "Inactivo"
    case hardware = "VideoToolbox (HW)"
    case softwareOpenH264 = "OpenH264 (CPU pantalla apagada)"
}

/// Codificador H.264 híbrido:
/// - Primer plano: `VideoToolbox` (hardware, consumo mínimo de CPU).
/// - Segundo plano / pantalla bloqueada (o ante `kVTInvalidSessionErr -12903`):
///   conmuta automáticamente a `Cisco OpenH264` en CPU para que la proyección
///   a la moto NO se corte jamás al apagar la pantalla del iPhone.
public final class DualH264Encoder {
    public var onEncodedFrame: ((Data, Bool) -> Void)?
    public var onEncoderChanged: ((ActiveEncoderKind) -> Void)?
    public var onLog: ((String) -> Void)?

    public private(set) var activeKind: ActiveEncoderKind = .idle {
        didSet {
            if oldValue != activeKind {
                onEncoderChanged?(activeKind)
            }
        }
    }

    private let hwEncoder = HardwareH264Encoder()
    private let swEncoder = OpenH264EncoderBridge()
    private let lock = NSLock()
    private var isInBackground = false
    private var width = 480
    private var height = 800
    private var fps = 20
    private var bitrateBps = 4_500_000
    private var useBaselineProfile = false

    public init() {
        hwEncoder.onEncodedFrame = { [weak self] data, isKey in
            self?.onEncodedFrame?(data, isKey)
        }
        hwEncoder.onInvalidated = { [weak self] status in
            guard let self = self else { return }
            self.onLog?("[Encoder] VideoToolbox invalidado (status=\(status)). Cambiando a OpenH264 CPU.")
            self.lock.lock()
            self.isInBackground = true
            let w = self.width
            let h = self.height
            let f = self.fps
            let b = self.bitrateBps
            self.lock.unlock()
            _ = self.swEncoder.configure(withWidth: Int32(w), height: Int32(h), fps: Int32(f), bitrateBps: Int32(b))
            self.activeKind = .softwareOpenH264
        }
    }

    public func configure(width: Int, height: Int, fps: Int, bitrateBps: Int, useBaselineProfile: Bool = false) {
        let alignedW = max(64, width & ~0x0F)
        let alignedH = max(64, height & ~0x0F)
        let safeFPS = max(5, min(30, fps))
        let safeBitrate = max(600_000, min(8_000_000, bitrateBps))

        lock.lock()
        self.width = alignedW
        self.height = alignedH
        self.fps = safeFPS
        self.bitrateBps = safeBitrate
        self.useBaselineProfile = useBaselineProfile
        let bg = self.isInBackground
        lock.unlock()

        if bg {
            hwEncoder.invalidate()
            if swEncoder.configure(withWidth: Int32(alignedW), height: Int32(alignedH), fps: Int32(safeFPS), bitrateBps: Int32(safeBitrate)) {
                activeKind = .softwareOpenH264
            }
        } else {
            if hwEncoder.configure(width: alignedW, height: alignedH, fps: safeFPS, bitrateBps: safeBitrate, useBaselineProfile: useBaselineProfile) {
                swEncoder.invalidate()
                activeKind = .hardware
            } else if swEncoder.configure(withWidth: Int32(alignedW), height: Int32(alignedH), fps: Int32(safeFPS), bitrateBps: Int32(safeBitrate)) {
                activeKind = .softwareOpenH264
            }
        }
    }

    public func setBackgroundMode(_ inBackground: Bool) {
        lock.lock()
        let changed = (isInBackground != inBackground)
        isInBackground = inBackground
        let w = width
        let h = height
        let f = fps
        let b = bitrateBps
        let base = useBaselineProfile
        lock.unlock()

        guard changed else { return }

        if inBackground {
            onLog?("[Encoder] Pantalla apagada/background -> activando OpenH264 (CPU)")
            hwEncoder.invalidate()
            if swEncoder.configure(withWidth: Int32(w), height: Int32(h), fps: Int32(f), bitrateBps: Int32(b)) {
                swEncoder.requestKeyframe()
                activeKind = .softwareOpenH264
            }
        } else {
            onLog?("[Encoder] Primer plano -> intentando reactivar VideoToolbox (HW)")
            if hwEncoder.configure(width: w, height: h, fps: f, bitrateBps: b, useBaselineProfile: base) {
                swEncoder.invalidate()
                hwEncoder.requestKeyframe()
                activeKind = .hardware
            } else {
                activeKind = .softwareOpenH264
            }
        }
    }

    public func requestKeyframe() {
        hwEncoder.requestKeyframe()
        swEncoder.requestKeyframe()
    }

    public func encode(pixelBuffer: CVPixelBuffer) {
        lock.lock()
        let bg = isInBackground
        let w = width
        let h = height
        let f = fps
        let b = bitrateBps
        lock.unlock()

        if !bg {
            let status = hwEncoder.encode(pixelBuffer: pixelBuffer)
            if status == noErr {
                activeKind = .hardware
                return
            }
            // Fallback inmediato si iOS revoca VideoToolbox en ese instante
            if status == kVTInvalidSessionErr || status == kVTVideoEncoderMalfunctionErr || status == -12911 {
                onLog?("[Encoder] Fallback inmediato a OpenH264 tras status=\(status)")
                lock.lock()
                isInBackground = true
                lock.unlock()
            } else {
                return
            }
        }

        if !swEncoder.isConfigured {
            _ = swEncoder.configure(withWidth: Int32(w), height: Int32(h), fps: Int32(f), bitrateBps: Int32(b))
        }
        var isKey: ObjCBool = false
        if let encoded = swEncoder.encode(pixelBuffer, isKeyframe: &isKey), !encoded.isEmpty {
            activeKind = .softwareOpenH264
            onEncodedFrame?(encoded, isKey.boolValue)
        }
    }

    public func stop() {
        hwEncoder.invalidate()
        swEncoder.invalidate()
        activeKind = .idle
    }
}
