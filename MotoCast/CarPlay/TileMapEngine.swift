import Foundation
import UIKit

/// Descarga y cachea teselas de mapa raster (CartoDB Dark Matter / Voyager)
/// en memoria (`NSCache`) y en disco (`Caches/MotoCastTiles`) para renderizado
/// rápido y sin GPU en `CarPlayRenderer`.
public final class TileMapEngine {
    public static let tileSize: CGFloat = 256.0

    private let memoryCache = NSCache<NSString, UIImage>()
    private let diskCacheURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlight = Set<String>()
    private let fetchQueue = DispatchQueue(label: "com.kiden450.motocast.tiles", qos: .utility)

    public init() {
        memoryCache.countLimit = 180
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        diskCacheURL = caches.appendingPathComponent("MotoCastTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskCacheURL, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.httpAdditionalHeaders = ["User-Agent": "MotoCast-iOS/0.1 (QJMotor TFT Map)"]
        session = URLSession(configuration: cfg)
    }

    public func tile(z: Int, x: Int, y: Int, theme: CarPlayMapTheme) -> UIImage? {
        let maxIndex = 1 << max(0, min(19, z))
        guard y >= 0 && y < maxIndex else { return nil }
        let wrappedX = ((x % maxIndex) + maxIndex) % maxIndex
        let key = "\(theme.rawValue)_\(z)_\(wrappedX)_\(y)"
        let nsKey = key as NSString

        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }

        let fileURL = diskCacheURL.appendingPathComponent("\(key).png")
        if let diskData = try? Data(contentsOf: fileURL), let image = UIImage(data: diskData) {
            memoryCache.setObject(image, forKey: nsKey)
            return image
        }

        scheduleFetch(key: key, z: z, x: wrappedX, y: y, theme: theme, fileURL: fileURL)
        return nil
    }

    private func scheduleFetch(key: String, z: Int, x: Int, y: Int, theme: CarPlayMapTheme, fileURL: URL) {
        lock.lock()
        if inFlight.contains(key) {
            lock.unlock()
            return
        }
        inFlight.insert(key)
        lock.unlock()

        let sub = ["a", "b", "c"][abs(x + y) % 3]
        let urlString: String
        switch theme {
        case .dark:
            urlString = "https://\(sub).basemaps.cartocdn.com/dark_all/\(z)/\(x)/\(y).png"
        case .light:
            urlString = "https://\(sub).basemaps.cartocdn.com/rastertiles/voyager/\(z)/\(x)/\(y).png"
        }

        guard let url = URL(string: urlString) else {
            finishInFlight(key)
            return
        }

        fetchQueue.async { [weak self] in
            guard let self = self else { return }
            let task = self.session.dataTask(with: url) { [weak self] data, response, _ in
                guard let self = self else { return }
                defer { self.finishInFlight(key) }
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data = data,
                      let img = UIImage(data: data) else {
                    return
                }
                self.memoryCache.setObject(img, forKey: key as NSString)
                try? data.write(to: fileURL, options: .atomic)
            }
            task.resume()
        }
    }

    private func finishInFlight(_ key: String) {
        lock.lock()
        inFlight.remove(key)
        lock.unlock()
    }

    public func clearCache() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskCacheURL)
        try? FileManager.default.createDirectory(at: diskCacheURL, withIntermediateDirectories: true)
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
