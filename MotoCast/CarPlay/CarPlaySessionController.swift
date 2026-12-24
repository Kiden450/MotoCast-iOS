import Foundation
import UIKit
import CoreVideo
import CoreLocation

/// Controla el bucle de renderizado CPU (`CarPlayRenderer`) + codificación híbrida
/// (`DualH264Encoder`: VideoToolbox en primer plano / OpenH264 cuando la pantalla está apagada).
public final class CarPlaySessionController: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var previewImage: UIImage?

    public var onEncodedFrame: ((Data) -> Void)?
    public var onEncoderChanged: ((ActiveEncoderKind) -> Void)?
    public var onLog: ((String) -> Void)?

    private let keepAlive: BackgroundKeepAlive
    private let navigation: NavigationManager
    private let nowPlaying: NowPlayingMonitor
    private let renderer = CarPlayRenderer()
    private let encoder = DualH264Encoder()

    private let renderQueue = DispatchQueue(label: "com.kiden450.motocast.carplay.render", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let stateLock = NSLock()
    private var config = StreamConfig()
    private var canvasWidth = 480
    private var canvasHeight = 640
    private var frameCounter = 0
    private var isAppActive = true

    public init(keepAlive: BackgroundKeepAlive, navigation: NavigationManager, nowPlaying: NowPlayingMonitor) {
        self.keepAlive = keepAlive
        self.navigation = navigation
        self.nowPlaying = nowPlaying

        encoder.onEncodedFrame = { [weak self] data, _ in
            self?.onEncodedFrame?(data)
        }
        encoder.onEncoderChanged = { [weak self] kind in
            self?.onEncoderChanged?(kind)
        }
        encoder.onLog = { [weak self] msg in
            self?.onLog?(msg)
        }

        keepAlive.onLocationUpdate = { [weak navigation] loc in
            navigation?.updateProgress(with: loc)
        }
    }

    public func updateConfig(_ newConfig: StreamConfig, negotiatedWidth: Int, negotiatedHeight: Int) {
        let size = newConfig.effectiveCanvasSize(negotiatedWidth: negotiatedWidth, negotiatedHeight: negotiatedHeight)
        stateLock.lock()
        config = newConfig
        canvasWidth = size.width
        canvasHeight = size.height
        navigation.voiceGuidanceEnabled = newConfig.voiceGuidanceEnabled
        stateLock.unlock()

        if isRunning {
            let bitrate = Int(newConfig.bitrateMbps * 1_000_000)
            encoder.configure(
                width: size.width,
                height: size.height,
                fps: newConfig.carPlayFPS,
                bitrateBps: bitrate,
                useBaselineProfile: newConfig.useBaselineProfile
            )
            rescheduleTimer(fps: newConfig.carPlayFPS)
        }
    }

    public func setBackgroundMode(_ inBackground: Bool) {
        stateLock.lock()
        isAppActive = !inBackground
        stateLock.unlock()
        encoder.setBackgroundMode(inBackground)
    }

    public func requestKeyframe() {
        encoder.requestKeyframe()
    }

    public func start() {
        guard !isRunning else { return }

        stateLock.lock()
        let w = canvasWidth
        let h = canvasHeight
        let fps = max(5, min(25, config.carPlayFPS))
        let bitrate = Int(config.bitrateMbps * 1_000_000)
        let baseline = config.useBaselineProfile
        stateLock.unlock()

        encoder.configure(width: w, height: h, fps: fps, bitrateBps: bitrate, useBaselineProfile: baseline)
        encoder.requestKeyframe()

        isRunning = true
        onLog?("[CarPlay] Iniciado (\(w)x\(h) @ \(fps) fps, sin velocímetro/RPM)")
        rescheduleTimer(fps: fps)
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        encoder.stop()
        DispatchQueue.main.async {
            self.isRunning = false
        }
        onLog?("[CarPlay] Detenido")
    }

    private func rescheduleTimer(fps: Int) {
        timer?.cancel()
        let safeFPS = max(5, min(25, fps))
        let t = DispatchSource.makeTimerSource(queue: renderQueue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(safeFPS), leeway: .milliseconds(8))
        t.setEventHandler { [weak self] in
            self?.renderTick()
        }
        timer = t
        t.resume()
    }

    private func renderTick() {
        stateLock.lock()
        let cfg = config
        let w = canvasWidth
        let h = canvasHeight
        let appActive = isAppActive
        stateLock.unlock()

        let loc: CLLocation?
        let heading: Double?
        let routeSnap = navigation.snapshot
        let track = nowPlaying.current

        if navigation.previewRouteOnMap, let previewCenter = navigation.routePreviewCenter {
            // Modo previsualización GPX/ruta: centrar sobre el track con Norte arriba
            loc = CLLocation(latitude: previewCenter.latitude, longitude: previewCenter.longitude)
            heading = 0.0
        } else {
            loc = keepAlive.lastLocation
            heading = keepAlive.currentHeading
        }

        guard let pb = renderer.renderFrame(
            width: w,
            height: h,
            config: cfg,
            location: loc,
            heading: heading,
            route: routeSnap,
            nowPlaying: track
        ) else {
            return
        }

        encoder.encode(pixelBuffer: pb)

        frameCounter += 1
        // Actualizar vista previa en el móvil a ~2 fps para ahorrar batería
        if frameCounter % 7 == 0 && appActive {
            if let preview = Self.makeUIImage(from: pb) {
                DispatchQueue.main.async {
                    self.previewImage = preview
                }
            }
        }
    }

    private static func makeUIImage(from pixelBuffer: CVPixelBuffer) -> UIImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info),
              let cg = ctx.makeImage() else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
}
