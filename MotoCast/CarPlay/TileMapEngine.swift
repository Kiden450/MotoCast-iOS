import Foundation
import UIKit
import CoreGraphics

/// Descarga y cachea teselas de mapas gratuitos (sin API key):
/// - Callejero Oscuro (ESRI World Street Map filtrado a modo nocturno en CPU)
/// - Callejero Claro (ESRI World Street Map)
/// - OpenStreetMap
/// - Moto / Trail (OpenTopoMap)
/// - Satélite (ESRI World Imagery)
public final class TileMapEngine {
    public static let tileSize: CGFloat = 256.0
    private static let cachePrefix = "v2_"

    private let memoryCache = NSCache<NSString, UIImage>()
    private let diskCacheURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlight = Set<String>()
    private var failedAt: [String: CFAbsoluteTime] = [:]
    private let fetchQueue = DispatchQueue(label: "com.kiden450.motocast.tiles", qos: .utility)

    public init() {
        memoryCache.countLimit = 220
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        diskCacheURL = caches.appendingPathComponent("MotoCastTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskCacheURL, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.httpAdditionalHeaders = ["User-Agent": "MotoCast-iOS/0.2 (+https://github.com/Kiden450/MotoCast-iOS)"]
        session = URLSession(configuration: cfg)

        purgeLegacyCache()
    }

    /// Elimina teselas antiguas de CartoDB ("API KEY REQUIRED") cacheadas en v0.1.0.
    private func purgeLegacyCache() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: diskCacheURL, includingPropertiesForKeys: nil) else { return }
        for url in items {
            if !url.lastPathComponent.hasPrefix(Self.cachePrefix) {
                try? fm.removeItem(at: url)
            }
        }
    }

    public func tile(z: Int, x: Int, y: Int, style: CarPlayMapStyle) -> UIImage? {
        let maxIndex = 1 << max(0, min(19, z))
        guard y >= 0 && y < maxIndex else { return nil }
        let wrappedX = ((x % maxIndex) + maxIndex) % maxIndex
        let key = "\(Self.cachePrefix)\(style.rawValue)_\(z)_\(wrappedX)_\(y)"
        let nsKey = key as NSString

        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }

        let fileURL = diskCacheURL.appendingPathComponent("\(key).png")
        if let diskData = try? Data(contentsOf: fileURL), let image = UIImage(data: diskData) {
            memoryCache.setObject(image, forKey: nsKey)
            return image
        }

        scheduleFetch(key: key, z: z, x: wrappedX, y: y, style: style, fileURL: fileURL)
        return nil
    }

    private func scheduleFetch(key: String, z: Int, x: Int, y: Int, style: CarPlayMapStyle, fileURL: URL) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if inFlight.contains(key) {
            lock.unlock()
            return
        }
        if let lastFail = failedAt[key], now - lastFail < 10.0 {
            lock.unlock()
            return
        }
        inFlight.insert(key)
        lock.unlock()

        let urlString: String
        switch style {
        case .streetDark, .streetLight:
            urlString = "https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/\(z)/\(y)/\(x)"
        case .osm:
            urlString = "https://tile.openstreetmap.org/\(z)/\(x)/\(y).png"
        case .topo:
            let sub = ["a", "b", "c"][abs(x + y) % 3]
            urlString = "https://\(sub).tile.opentopomap.org/\(z)/\(x)/\(y).png"
        case .satellite:
            urlString = "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/\(z)/\(y)/\(x)"
        }

        guard let url = URL(string: urlString) else {
            finishInFlight(key, failed: true)
            return
        }

        fetchQueue.async { [weak self] in
            guard let self = self else { return }
            let task = self.session.dataTask(with: url) { [weak self] data, response, _ in
                guard let self = self else { return }
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data = data,
                      data.count > 200,
                      var img = UIImage(data: data) else {
                    self.finishInFlight(key, failed: true)
                    return
                }

                var dataToCache = data
                if style == .streetDark, let darkImg = Self.applyDarkModeFilter(to: img) {
                    img = darkImg
                    if let png = darkImg.pngData() {
                        dataToCache = png
                    }
                }

                self.memoryCache.setObject(img, forKey: key as NSString)
                try? dataToCache.write(to: fileURL, options: .atomic)
                self.finishInFlight(key, failed: false)
            }
            task.resume()
        }
    }

    private func finishInFlight(_ key: String, failed: Bool) {
        lock.lock()
        inFlight.remove(key)
        if failed {
            failedAt[key] = CFAbsoluteTimeGetCurrent()
        } else {
            failedAt.removeValue(forKey: key)
        }
        lock.unlock()
    }

    public func clearCache() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskCacheURL)
        try? FileManager.default.createDirectory(at: diskCacheURL, withIntermediateDirectories: true)
    }

    /// Transforma un tile claro (ESRI Street) a un estilo oscuro nocturno tipo CarPlay en CPU.
    private static func applyDarkModeFilter(to image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        let bpr = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bpr)

        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info) else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let count = w * h
        for i in 0..<count {
            let idx = i * 4
            let r = Int(pixels[idx])
            let g = Int(pixels[idx + 1])
            let b = Int(pixels[idx + 2])

            // Inversión suave con tinte azulado pizarra para carreteras y etiquetas legibles
            let invR = 255 - r
            let invG = 255 - g
            let invB = 255 - b

            // Realzar contraste ligeramente en carreteras/textos
            let lum = (invR * 77 + invG * 150 + invB * 29) >> 8
            var nr = (lum * 92) / 100
            var ng = (lum * 98) / 100
            var nb = (lum * 108) / 100

            // Preservar ligeramente el color de agua (azul original) y zonas verdes
            if b > r + 18 && b > g + 6 {
                nr = max(12, nr / 2)
                ng = max(24, ng * 6 / 10)
                nb = min(255, max(48, nb + 28))
            } else if g > r + 12 && g > b + 8 {
                nr = max(10, nr * 7 / 10)
                ng = min(255, ng + 10)
                nb = max(14, nb * 7 / 10)
            }

            // Mantener fondo profundo estilo OLED (#0E1520) en zonas muy oscuras tras invertir
            if nr < 20 && ng < 24 && nb < 30 {
                nr = 14
                ng = 21
                nb = 32
            }

            pixels[idx] = UInt8(max(0, min(255, nr)))
            pixels[idx + 1] = UInt8(max(0, min(255, ng)))
            pixels[idx + 2] = UInt8(max(0, min(255, nb)))
        }

        guard let outCG = ctx.makeImage() else { return nil }
        return UIImage(cgImage: outCG)
    }

    /// Conversión Web Mercator (lat/lon -> coordenadas de tesela flotantes).
    public static func latLonToTile(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
        let clampedLat = max(-85.05112878, min(85.05112878, lat))
        let n = pow(2.0, Double(zoom))
        let x = (lon + 180.0) / 360.0 * n
        let latRad = clampedLat * .pi / 180.0
        let y = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * n
        return (x, y)
    }
}
