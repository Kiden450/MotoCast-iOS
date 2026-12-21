import Foundation
import AVFoundation
import CoreLocation

/// Mantiene activa la ejecución de MotoCast cuando el usuario bloquea la pantalla
/// del iPhone (modo CarPlay), combinando audio silencioso `.playback/.mixWithOthers`
/// y actualizaciones GPS en segundo plano.
public final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var isActive = false
    @Published public private(set) var lastLocation: CLLocation?
    @Published public private(set) var currentHeading: Double?
    @Published public private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined

    public var onLocationUpdate: ((CLLocation) -> Void)?
    public var onLog: ((String) -> Void)?

    private let locationManager = CLLocationManager()
    private var audioPlayer: AVAudioPlayer?
    private var audioRunning = false

    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
    }

    public func requestPermissions() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if locationManager.authorizationStatus == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }
    }

    public func start() {
        guard !isActive else { return }
        requestPermissions()
        startSilentAudio()
        startLocationUpdates()
        isActive = true
        onLog?("[KeepAlive] Activo (audio silencioso + GPS en segundo plano)")
    }

    public func stop() {
        guard isActive else { return }
        stopSilentAudio()
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        isActive = false
        onLog?("[KeepAlive] Detenido")
    }

    private func startLocationUpdates() {
        if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           modes.contains("location") {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        }
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }

    private func startSilentAudio() {
        guard !audioRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let wavData = Self.makeSilentWAV(durationSeconds: 1, sampleRate: 8000)
            let player = try AVAudioPlayer(data: wavData)
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            player.play()
            self.audioPlayer = player
            self.audioRunning = true
        } catch {
            onLog?("[KeepAlive] Error audio silencioso: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudio() {
        audioPlayer?.stop()
        audioPlayer = nil
        audioRunning = false
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        if isActive && (authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways) {
            startLocationUpdates()
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        lastLocation = loc
        // Solo actualizar rumbo con el GPS cuando la moto realmente está en movimiento (>1.5 m/s)
        // para evitar giros bruscos del mapa al estar parado.
        if loc.course >= 0 && loc.speed > 1.5 {
            currentHeading = smoothHeading(from: currentHeading, to: loc.course, alpha: 0.25)
        }
        onLocationUpdate?(loc)
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // Ignorar brújula ruidosa en parado: mantener el rumbo estable o norte arriba hasta avanzar
        guard let loc = lastLocation, loc.speed > 1.5 else {
            return
        }
        // Si ya tenemos course GPS fiable en marcha, priorizar GPS sobre magnetómetro
        if loc.course >= 0 {
            return
        }
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        if heading >= 0 {
            currentHeading = smoothHeading(from: currentHeading, to: heading, alpha: 0.15)
        }
    }

    private func smoothHeading(from old: Double?, to target: Double, alpha: Double) -> Double {
        guard let old = old else { return target }
        var delta = target - old
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }
        var next = old + delta * alpha
        while next < 0 { next += 360 }
        while next >= 360 { next -= 360 }
        return next
    }

    /// Genera un archivo WAV PCM mono 16-bit silencioso válido en memoria.
    private static func makeSilentWAV(durationSeconds: Int, sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(durationSeconds) * byteRate
        let riffSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }

        appendASCII("RIFF")
        appendU32(riffSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendU32(16)
        appendU16(1) // PCM
        appendU16(numChannels)
        appendU32(sampleRate)
        appendU32(byteRate)
        appendU16(blockAlign)
        appendU16(bitsPerSample)
        appendASCII("data")
        appendU32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
