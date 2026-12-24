import Foundation
import CoreGraphics
import CoreVideo
import CoreLocation
import UIKit

/// Renderizador 100% CPU (`CoreGraphics` -> `CVPixelBuffer BGRA`) para el modo CarPlay.
/// Funciona perfectamente con la pantalla del iPhone apagada porque NO depende de GPU/Metal.
///
/// Regla de diseño explícita: NUNCA dibuja velocidad, RPM, marcha, altitud ni datos de viaje
/// porque la QJMotor SRT 450 RX ya los muestra en su panel fijo inferior.
public final class CarPlayRenderer {
    private let tileEngine = TileMapEngine()
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    // Coordenada por defecto (Cártama, Málaga) hasta recibir primer fix GPS
    private static let defaultCoord = CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    public init() {}

    public func renderFrame(
        width: Int,
        height: Int,
        config: StreamConfig,
        location: CLLocation?,
        heading: Double?,
        route: ActiveRouteSnapshot?,
        nowPlaying: NowPlayingInfo
    ) -> CVPixelBuffer? {
        let w = max(64, width & ~0x0F)
        let h = max(64, height & ~0x0F)
        guard let pixelBuffer = dequeuePixelBuffer(width: w, height: h) else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: baseAddress,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Voltear sistema de coordenadas a origen arriba-izquierda (estilo UIKit)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        // Fondo sólido
        let isDark = config.mapStyle.isDarkUI
        let bgColor: CGColor = isDark
            ? CGColor(red: 0.05, green: 0.08, blue: 0.13, alpha: 1.0)
            : CGColor(red: 0.92, green: 0.94, blue: 0.96, alpha: 1.0)
        ctx.setFillColor(bgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Área útil descontando márgenes
        let mL = CGFloat(max(0, min(w / 3, config.margins.left)))
        let mR = CGFloat(max(0, min(w / 3, config.margins.right)))
        let mT = CGFloat(max(0, min(h / 3, config.margins.top)))
        let mB = CGFloat(max(0, min(h / 3, config.margins.bottom)))
        let safeRect = CGRect(x: mL, y: mT, width: max(64, CGFloat(w) - mL - mR), height: max(64, CGFloat(h) - mT - mB))

        ctx.saveGState()
        ctx.clip(to: safeRect)

        // Aplicar rotación y compensación anamórfica para evitar imagen achatada en la moto
        let centerX = safeRect.midX
        let centerY = safeRect.midY
        ctx.translateBy(x: centerX, y: centerY)
        if config.rotation != .deg0 {
            ctx.rotate(by: CGFloat(config.rotation.rawValue) * .pi / 180.0)
        }

        let drawW: CGFloat
        let drawH: CGFloat
        if config.rotation == .deg90 || config.rotation == .deg270 {
            drawW = safeRect.height
            drawH = safeRect.width
        } else {
            drawW = safeRect.width
            drawH = safeRect.height
        }

        let aspectComp = max(0.5, min(2.0, CGFloat(config.aspectCompensation)))
        let virtualW = drawW / aspectComp
        let virtualH = drawH
        ctx.scaleBy(x: aspectComp, y: 1.0)
        ctx.translateBy(x: -virtualW / 2, y: -virtualH / 2)

        let canvasRect = CGRect(x: 0, y: 0, width: virtualW, height: virtualH)
        let coord = location?.coordinate ?? Self.defaultCoord
        let activeHeading = (config.headingUp ? (heading ?? 0.0) : 0.0)

        // 1. Mapa full-bleed (100% del canvas, cero barras laterales)
        drawMapAndRoute(
            in: ctx,
            rect: canvasRect,
            center: coord,
            headingDeg: activeHeading,
            zoom: max(12, min(18, config.mapZoom)),
            style: config.mapStyle,
            route: route
        )

        // 2. Banner superior de maniobra / nombre de ruta GPX
        if let route = route {
            if let step = route.currentStep {
                drawCarPlayManeuverBanner(in: ctx, rect: canvasRect, route: route, step: step)
            } else {
                drawGPXRouteBanner(in: ctx, rect: canvasRect, route: route, isDark: isDark)
            }
        }

        // 3. Dock inferior compacto estilo Apple CarPlay (solo reloj + música, NUNCA velocidad ni RPM)
        if config.showBottomDock {
            drawCarPlayBottomDock(
                in: ctx,
                rect: canvasRect,
                isDark: isDark,
                nowPlaying: nowPlaying
            )
        }

        ctx.restoreGState()
        return pixelBuffer
    }

    private func drawMapAndRoute(
        in ctx: CGContext,
        rect: CGRect,
        center: CLLocationCoordinate2D,
        headingDeg: Double,
        zoom: Int,
        style: CarPlayMapStyle,
        route: ActiveRouteSnapshot?
    ) {
        let tilePx = TileMapEngine.tileSize
        let centerTile = TileMapEngine.latLonToTile(lat: center.latitude, lon: center.longitude, zoom: zoom)
        // Desplazar la flecha un poco hacia abajo para ver más carretera por delante
        let anchor = CGPoint(x: rect.midX, y: rect.height * 0.62)
        let headingRad = CGFloat(headingDeg) * .pi / 180.0

        ctx.saveGState()
        ctx.translateBy(x: anchor.x, y: anchor.y)
        ctx.rotate(by: -headingRad)

        let diag = hypot(rect.width, rect.height)
        let halfTiles = Int(ceil((diag / 2.0) / tilePx)) + 1
        let baseTileX = Int(floor(centerTile.x))
        let baseTileY = Int(floor(centerTile.y))
        let fracX = CGFloat(centerTile.x - floor(centerTile.x))
        let fracY = CGFloat(centerTile.y - floor(centerTile.y))

        for dx in -halfTiles...halfTiles {
            for dy in -halfTiles...halfTiles {
                let tx = baseTileX + dx
                let ty = baseTileY + dy
                let drawX = (CGFloat(dx) - fracX) * tilePx
                let drawY = (CGFloat(dy) - fracY) * tilePx
                let tileRect = CGRect(x: drawX, y: drawY, width: tilePx + 0.5, height: tilePx + 0.5)

                if let uiImage = tileEngine.tile(z: zoom, x: tx, y: ty, style: style),
                   let cgImage = uiImage.cgImage {
                    ctx.saveGState()
                    ctx.translateBy(x: tileRect.minX, y: tileRect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: tileRect.width, height: tileRect.height))
                    ctx.restoreGState()
                }
            }
        }

        // Polilínea de ruta estilo CarPlay / GPX (borde oscuro + línea brillante)
        if let route = route, route.coordinates.count >= 2 {
            let path = CGMutablePath()
            for (index, pt) in route.coordinates.enumerated() {
                let tilePt = TileMapEngine.latLonToTile(lat: pt.latitude, lon: pt.longitude, zoom: zoom)
                let px = CGFloat(tilePt.x - centerTile.x) * tilePx
                let py = CGFloat(tilePt.y - centerTile.y) * tilePx
                if index == 0 {
                    path.move(to: CGPoint(x: px, y: py))
                } else {
                    path.addLine(to: CGPoint(x: px, y: py))
                }
            }

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(red: 0.02, green: 0.25, blue: 0.18, alpha: 0.88))
            ctx.setLineWidth(12)
            ctx.strokePath()

            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(red: 0.13, green: 0.88, blue: 0.58, alpha: 1.0))
            ctx.setLineWidth(7)
            ctx.strokePath()

            // Marcador circular en inicio y fin de ruta GPX
            if route.isGPX, let first = route.coordinates.first, let last = route.coordinates.last {
                let fPt = TileMapEngine.latLonToTile(lat: first.latitude, lon: first.longitude, zoom: zoom)
                let fx = CGFloat(fPt.x - centerTile.x) * tilePx
                let fy = CGFloat(fPt.y - centerTile.y) * tilePx
                ctx.setFillColor(CGColor(red: 0.13, green: 0.88, blue: 0.58, alpha: 1.0))
                ctx.fillEllipse(in: CGRect(x: fx - 8, y: fy - 8, width: 16, height: 16))
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(2.5)
                ctx.strokeEllipse(in: CGRect(x: fx - 8, y: fy - 8, width: 16, height: 16))

                let lPt = TileMapEngine.latLonToTile(lat: last.latitude, lon: last.longitude, zoom: zoom)
                let lx = CGFloat(lPt.x - centerTile.x) * tilePx
                let ly = CGFloat(lPt.y - centerTile.y) * tilePx
                ctx.setFillColor(CGColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 1.0))
                ctx.fillEllipse(in: CGRect(x: lx - 8, y: ly - 8, width: 16, height: 16))
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(2.5)
                ctx.strokeEllipse(in: CGRect(x: lx - 8, y: ly - 8, width: 16, height: 16))
            }
        }

        ctx.restoreGState()

        // Flecha de posición (siempre nítida y apuntando hacia delante)
        drawNavigationChevron(in: ctx, at: anchor)
    }

    private func drawNavigationChevron(in ctx: CGContext, at point: CGPoint) {
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y)

        ctx.setFillColor(CGColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 0.28))
        ctx.fillEllipse(in: CGRect(x: -24, y: -24, width: 48, height: 48))

        let chevron = CGMutablePath()
        chevron.move(to: CGPoint(x: 0, y: -16))
        chevron.addLine(to: CGPoint(x: 13, y: 12))
        chevron.addLine(to: CGPoint(x: 0, y: 6))
        chevron.addLine(to: CGPoint(x: -13, y: 12))
        chevron.closeSubpath()

        ctx.addPath(chevron)
        ctx.setFillColor(CGColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1.0))
        ctx.fillPath()

        ctx.addPath(chevron)
        ctx.setStrokeColor(CGColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 1.0))
        ctx.setLineWidth(3)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawGPXRouteBanner(in ctx: CGContext, rect: CGRect, route: ActiveRouteSnapshot, isDark: Bool) {
        let pad: CGFloat = 12
        let bannerH: CGFloat = min(64, max(50, rect.height * 0.10))
        let bannerRect = CGRect(x: pad, y: pad, width: rect.width - pad * 2, height: bannerH)
        let path = UIBezierPath(roundedRect: bannerRect, cornerRadius: 16).cgPath

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(isDark
            ? CGColor(red: 0.05, green: 0.34, blue: 0.24, alpha: 0.92)
            : CGColor(red: 0.04, green: 0.42, blue: 0.29, alpha: 0.94))
        ctx.fillPath()
        ctx.restoreGState()

        UIGraphicsPushContext(ctx)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(17, bannerH * 0.32), weight: .bold),
            .foregroundColor: UIColor.white
        ]
        let pStyle = NSMutableParagraphStyle()
        pStyle.lineBreakMode = .byTruncatingTail
        var nameAttrs = titleAttrs
        nameAttrs[.paragraphStyle] = pStyle

        let distText = Self.formatDistance(route.remainingDistanceMeters)
        let distSize = (distText as NSString).size(withAttributes: titleAttrs)
        (distText as NSString).draw(
            at: CGPoint(x: bannerRect.maxX - 14 - distSize.width, y: bannerRect.midY - distSize.height / 2),
            withAttributes: titleAttrs
        )

        let label = "GPX · \(route.destinationName)"
        let nameW = max(40, bannerRect.width - 28 - distSize.width - 10)
        (label as NSString).draw(
            in: CGRect(x: bannerRect.minX + 14, y: bannerRect.midY - distSize.height / 2, width: nameW, height: distSize.height + 4),
            withAttributes: nameAttrs
        )
        UIGraphicsPopContext()
    }

    private func drawCarPlayManeuverBanner(
        in ctx: CGContext,
        rect: CGRect,
        route: ActiveRouteSnapshot,
        step: RouteStep
    ) {
        let pad: CGFloat = 12
        let bannerH: CGFloat = min(92, max(70, rect.height * 0.145))
        let bannerRect = CGRect(x: pad, y: pad, width: rect.width - pad * 2, height: bannerH)
        let path = UIBezierPath(roundedRect: bannerRect, cornerRadius: 18).cgPath

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.05, green: 0.36, blue: 0.25, alpha: 0.94))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 0.55))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        let iconRect = CGRect(x: bannerRect.minX + 14, y: bannerRect.midY - 20, width: 40, height: 40)
        drawTurnIcon(in: ctx, rect: iconRect, type: step.maneuverType, modifier: step.modifier)

        let textX = iconRect.maxX + 12
        let textW = bannerRect.maxX - textX - 14

        let distText = Self.formatDistance(route.distanceToNextTurnMeters)
        UIGraphicsPushContext(ctx)
        let distAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(26, bannerH * 0.34), weight: .bold),
            .foregroundColor: UIColor.white
        ]
        (distText as NSString).draw(in: CGRect(x: textX, y: bannerRect.minY + 10, width: textW * 0.62, height: 32), withAttributes: distAttrs)

        let etaText = Self.formatETA(seconds: route.remainingDurationSeconds)
        let etaAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(16, bannerH * 0.22), weight: .semibold),
            .foregroundColor: UIColor(white: 1.0, alpha: 0.88)
        ]
        let etaSize = (etaText as NSString).size(withAttributes: etaAttrs)
        (etaText as NSString).draw(at: CGPoint(x: bannerRect.maxX - 14 - etaSize.width, y: bannerRect.minY + 14), withAttributes: etaAttrs)

        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(17, bannerH * 0.22), weight: .medium),
            .foregroundColor: UIColor(white: 0.96, alpha: 0.95)
        ]
        (step.instruction as NSString).draw(in: CGRect(x: textX, y: bannerRect.minY + bannerH * 0.50, width: textW, height: bannerH * 0.42), withAttributes: subAttrs)
        UIGraphicsPopContext()
    }

    private func drawTurnIcon(in ctx: CGContext, rect: CGRect, type: String, modifier: String) {
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(4.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let cx = rect.midX
        let bottom = rect.maxY - 4
        let top = rect.minY + 6

        if type == "arrive" {
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - 7, y: rect.midY - 7, width: 14, height: 14))
        } else if modifier.contains("left") {
            ctx.move(to: CGPoint(x: cx + 6, y: bottom))
            ctx.addLine(to: CGPoint(x: cx + 6, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.minX + 6, y: rect.midY))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: rect.minX + 14, y: rect.midY - 8))
            ctx.addLine(to: CGPoint(x: rect.minX + 6, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.minX + 14, y: rect.midY + 8))
            ctx.strokePath()
        } else if modifier.contains("right") {
            ctx.move(to: CGPoint(x: cx - 6, y: bottom))
            ctx.addLine(to: CGPoint(x: cx - 6, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.maxX - 6, y: rect.midY))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: rect.maxX - 14, y: rect.midY - 8))
            ctx.addLine(to: CGPoint(x: rect.maxX - 6, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.maxX - 14, y: rect.midY + 8))
            ctx.strokePath()
        } else {
            ctx.move(to: CGPoint(x: cx, y: bottom))
            ctx.addLine(to: CGPoint(x: cx, y: top))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: cx - 9, y: top + 10))
            ctx.addLine(to: CGPoint(x: cx, y: top))
            ctx.addLine(to: CGPoint(x: cx + 9, y: top + 10))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawCarPlayBottomDock(
        in ctx: CGContext,
        rect: CGRect,
        isDark: Bool,
        nowPlaying: NowPlayingInfo
    ) {
        let pad: CGFloat = 12
        let dockH: CGFloat = min(56, max(44, rect.height * 0.085))
        let dockRect = CGRect(x: pad, y: rect.maxY - dockH - pad, width: rect.width - pad * 2, height: dockH)
        let path = UIBezierPath(roundedRect: dockRect, cornerRadius: dockH * 0.42).cgPath

        ctx.saveGState()
        ctx.addPath(path)
        let fillColor = isDark
            ? CGColor(red: 0.06, green: 0.09, blue: 0.14, alpha: 0.88)
            : CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.90)
        ctx.setFillColor(fillColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: isDark ? 0.16 : 0.40))
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let textColor: UIColor = isDark ? .white : UIColor(white: 0.1, alpha: 1.0)
        let subColor: UIColor = isDark ? UIColor(white: 0.72, alpha: 1.0) : UIColor(white: 0.35, alpha: 1.0)

        UIGraphicsPushContext(ctx)

        let timeStr = clockFormatter.string(from: Date())
        let timeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: min(20, dockH * 0.40), weight: .bold),
            .foregroundColor: textColor
        ]
        let timeSize = (timeStr as NSString).size(withAttributes: timeAttrs)
        (timeStr as NSString).draw(
            at: CGPoint(x: dockRect.minX + 16, y: dockRect.midY - timeSize.height / 2),
            withAttributes: timeAttrs
        )

        let sepX = dockRect.minX + 16 + timeSize.width + 12
        ctx.setFillColor(subColor.withAlphaComponent(0.4).cgColor)
        ctx.fill(CGRect(x: sepX, y: dockRect.minY + 12, width: 1, height: dockH - 24))

        let musicX = sepX + 12
        let musicW = dockRect.maxX - musicX - 16
        let notePrefix = nowPlaying.isPlaying ? "♪ " : ""
        let musicTitle = nowPlaying.artist.isEmpty
            ? "\(notePrefix)\(nowPlaying.title)"
            : "\(notePrefix)\(nowPlaying.title) · \(nowPlaying.artist)"
        let pStyle = NSMutableParagraphStyle()
        pStyle.lineBreakMode = .byTruncatingTail
        let musicAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(15, dockH * 0.30), weight: .medium),
            .foregroundColor: nowPlaying.isPlaying ? textColor : subColor,
            .paragraphStyle: pStyle
        ]
        let mSize = (musicTitle as NSString).size(withAttributes: musicAttrs)
        (musicTitle as NSString).draw(
            in: CGRect(x: musicX, y: dockRect.midY - mSize.height / 2, width: max(20, musicW), height: mSize.height + 2),
            withAttributes: musicAttrs
        )

        UIGraphicsPopContext()
    }

    private func dequeuePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            var pool: CVPixelBufferPool?
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            guard status == kCVReturnSuccess else { return nil }
            pixelBufferPool = pool
            poolWidth = width
            poolHeight = height
        }

        guard let pool = pixelBufferPool else { return nil }
        var pb: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        return status == kCVReturnSuccess ? pb : nil
    }

    private static func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        let rounded = max(10, Int((meters / 10).rounded() * 10))
        return "\(rounded) m"
    }

    private static func formatETA(seconds: Double) -> String {
        let mins = max(1, Int((seconds / 60.0).rounded()))
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return "\(mins) min"
    }
}
