import Foundation
import CoreLocation
import MapKit
import AVFoundation

public struct RouteStep: Equatable {
    public let instruction: String
    public let streetName: String
    public let distanceMeters: Double
    public let maneuverType: String
    public let modifier: String
    public let location: CLLocationCoordinate2D

    public static func == (lhs: RouteStep, rhs: RouteStep) -> Bool {
        lhs.instruction == rhs.instruction &&
        lhs.streetName == rhs.streetName &&
        lhs.location.latitude == rhs.location.latitude &&
        lhs.location.longitude == rhs.location.longitude
    }
}

public struct ActiveRouteSnapshot {
    public let destinationName: String
    public let coordinates: [CLLocationCoordinate2D]
    public let currentStep: RouteStep?
    public let distanceToNextTurnMeters: Double
    public let remainingDistanceMeters: Double
    public let remainingDurationSeconds: Double
    public let isGPX: Bool
}

/// Navegación nativa con **Apple MapKit** (`MKLocalSearchCompleter`, `MKLocalSearch`, `MKDirections`),
/// importación robusta de rutas `.gpx` (OsmAnd, DMD2, Wikiloc, Kurviger, Calimoto...)
/// y guía por voz en español (`AVSpeechSynthesizer`) compatible con pantalla apagada.
public final class NavigationManager: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published public var searchQuery: String = "" {
        didSet {
            handleQueryChanged(searchQuery)
        }
    }
    @Published public private(set) var completions: [MKLocalSearchCompletion] = []
    @Published public private(set) var isSearching = false
    @Published public private(set) var destinationName: String = ""
    @Published public private(set) var routeCoordinates: [CLLocationCoordinate2D] = []
    @Published public private(set) var steps: [RouteStep] = []
    @Published public private(set) var currentStepIndex: Int = 0
    @Published public private(set) var distanceToNextTurn: Double = 0
    @Published public private(set) var remainingDistance: Double = 0
    @Published public private(set) var remainingDuration: Double = 0
    @Published public private(set) var lastStatus: String = ""
    @Published public private(set) var isGPXRoute: Bool = false
    @Published public private(set) var routePreviewCenter: CLLocationCoordinate2D?
    @Published public var previewRouteOnMap: Bool = false

    public var onLog: ((String) -> Void)?
    public var voiceGuidanceEnabled: Bool = true

    private let completer = MKLocalSearchCompleter()
    private let synthesizer = AVSpeechSynthesizer()
    private var lastAnnouncedKey: String = ""
    private var suppressCompleterUpdate = false
    private var activeOrigin: CLLocationCoordinate2D?

    public override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    public var hasActiveRoute: Bool {
        !routeCoordinates.isEmpty
    }

    public var snapshot: ActiveRouteSnapshot? {
        guard !routeCoordinates.isEmpty else { return nil }
        let step = currentStepIndex < steps.count ? steps[currentStepIndex] : nil
        return ActiveRouteSnapshot(
            destinationName: destinationName,
            coordinates: routeCoordinates,
            currentStep: step,
            distanceToNextTurnMeters: distanceToNextTurn,
            remainingDistanceMeters: remainingDistance,
            remainingDurationSeconds: remainingDuration,
            isGPX: isGPXRoute
        )
    }

    private func handleQueryChanged(_ query: String) {
        if suppressCompleterUpdate { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            completions = []
            isSearching = false
            return
        }
        isSearching = true
        if let origin = activeOrigin {
            completer.region = MKCoordinateRegion(
                center: origin,
                latitudinalMeters: 100_000,
                longitudinalMeters: 100_000
            )
        }
        completer.queryFragment = trimmed
    }

    public func updateSearchCenter(_ location: CLLocation?) {
        activeOrigin = location?.coordinate
    }

    // MARK: - MKLocalSearchCompleterDelegate

    public func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        DispatchQueue.main.async {
            self.completions = Array(completer.results.prefix(6))
            self.isSearching = false
            self.lastStatus = self.completions.isEmpty ? "Sin sugerencias" : "\(self.completions.count) sugerencia(s)"
        }
    }

    public func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.isSearching = false
            self.lastStatus = "Error buscando: \(error.localizedDescription)"
        }
        onLog?("[MapKit] Error autocompletado: \(error.localizedDescription)")
    }

    // MARK: - Search & Apple MapKit Routing

    public func selectCompletion(_ completion: MKLocalSearchCompletion, from origin: CLLocationCoordinate2D) {
        let request = MKLocalSearch.Request(completion: completion)
        resolveAndRoute(request: request, fallbackTitle: completion.title, from: origin)
    }

    public func searchAndRouteFirst(query: String, from origin: CLLocationCoordinate2D) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = MKCoordinateRegion(center: origin, latitudinalMeters: 120_000, longitudinalMeters: 120_000)
        resolveAndRoute(request: request, fallbackTitle: trimmed, from: origin)
    }

    private func resolveAndRoute(request: MKLocalSearch.Request, fallbackTitle: String, from origin: CLLocationCoordinate2D) {
        DispatchQueue.main.async {
            self.isSearching = true
            self.completions = []
            self.lastStatus = "Buscando \(fallbackTitle)..."
        }

        let search = MKLocalSearch(request: request)
        search.start { [weak self] response, error in
            guard let self = self else { return }
            if let error = error {
                self.onLog?("[MapKit] Error búsqueda: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.isSearching = false
                    self.lastStatus = "No se encontró el destino: \(error.localizedDescription)"
                }
                return
            }
            guard let item = response?.mapItems.first else {
                DispatchQueue.main.async {
                    self.isSearching = false
                    self.lastStatus = "Sin resultados para «\(fallbackTitle)»"
                }
                return
            }
            let title = item.name ?? fallbackTitle
            self.calculateAppleRoute(from: origin, to: item.placemark.coordinate, title: title, isGPXPrefix: false)
        }
    }

    public func navigateToGPXStart(from origin: CLLocationCoordinate2D) {
        guard let start = routeCoordinates.first else { return }
        calculateAppleRoute(from: origin, to: start, title: "Inicio de \(destinationName)", isGPXPrefix: true)
    }

    private func calculateAppleRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        title: String,
        isGPXPrefix: Bool
    ) {
        let dirRequest = MKDirections.Request()
        dirRequest.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        dirRequest.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        dirRequest.transportType = .automobile
        dirRequest.requestsAlternateRoutes = false

        DispatchQueue.main.async {
            self.lastStatus = "Calculando ruta a \(title)..."
        }
        onLog?("[MapKit] Calculando ruta hacia \(title)")

        let directions = MKDirections(request: dirRequest)
        directions.calculate { [weak self] response, error in
            guard let self = self else { return }
            DispatchQueue.main.async { self.isSearching = false }

            if let error = error {
                self.onLog?("[MapKit] Error ruta: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.lastStatus = "No se pudo calcular ruta: \(error.localizedDescription)"
                }
                return
            }
            guard let route = response?.routes.first else {
                DispatchQueue.main.async { self.lastStatus = "Sin ruta disponible" }
                return
            }

            let poly = route.polyline
            var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: poly.pointCount)
            poly.getCoordinates(&coords, range: NSRange(location: 0, length: poly.pointCount))

            var parsedSteps: [RouteStep] = []
            for s in route.steps where s.distance > 0 || !s.instructions.isEmpty {
                let instr = s.instructions.isEmpty ? "Continúa" : s.instructions
                let lower = instr.lowercased()
                let mod: String
                if lower.contains("izquierda") {
                    mod = "left"
                } else if lower.contains("derecha") {
                    mod = "right"
                } else if lower.contains("vuelta") || lower.contains("sentido") {
                    mod = "uturn"
                } else {
                    mod = "straight"
                }
                let type = (s === route.steps.last) ? "arrive" : "turn"
                var stepCoord = destination
                if s.polyline.pointCount > 0 {
                    s.polyline.getCoordinates(&stepCoord, range: NSRange(location: 0, length: 1))
                }
                parsedSteps.append(RouteStep(
                    instruction: instr,
                    streetName: "",
                    distanceMeters: s.distance,
                    maneuverType: type,
                    modifier: mod,
                    location: stepCoord
                ))
            }

            let distKm = String(format: "%.1f km", route.distance / 1000.0)
            let mins = max(1, Int((route.expectedTravelTime / 60.0).rounded()))

            DispatchQueue.main.async {
                if isGPXPrefix {
                    // Anteponer el tramo hasta el inicio del GPX conservando el track original
                    self.routeCoordinates = coords + self.routeCoordinates
                    self.steps = parsedSteps
                    self.currentStepIndex = 0
                    self.previewRouteOnMap = false
                    self.lastStatus = "Guía al inicio: \(distKm) · \(mins) min"
                    self.speak("Ruta hacia el inicio de \(self.destinationName), \(mins) minutos")
                } else {
                    self.suppressCompleterUpdate = true
                    self.searchQuery = title
                    self.suppressCompleterUpdate = false
                    self.destinationName = title
                    self.routeCoordinates = coords
                    self.steps = parsedSteps
                    self.currentStepIndex = parsedSteps.count > 1 ? 1 : 0
                    self.distanceToNextTurn = parsedSteps.first?.distanceMeters ?? route.distance
                    self.remainingDistance = route.distance
                    self.remainingDuration = route.expectedTravelTime
                    self.isGPXRoute = false
                    self.routePreviewCenter = destination
                    self.previewRouteOnMap = false
                    self.lastAnnouncedKey = ""
                    self.lastStatus = "Ruta activa: \(title) · \(distKm) (\(mins) min)"
                    self.speak("Ruta iniciada hacia \(title), \(mins) minutos")
                }
            }
            self.onLog?("[MapKit] Ruta lista: \(title) (\(distKm), \(mins) min, \(coords.count) pts)")
        }
    }

    // MARK: - Robust GPX Import

    @discardableResult
    public func importGPX(from url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Algunos apps (WhatsApp / Files / OsmAnd) entregan URLs temporales; intentar copia defensiva si hace falta
        let data: Data
        if let direct = try? Data(contentsOf: url) {
            data = direct
        } else {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gpx")
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard (try? FileManager.default.copyItem(at: url, to: tmp)) != nil,
                  let copied = try? Data(contentsOf: tmp) else {
                let msg = "No se pudo leer «\(url.lastPathComponent)»"
                DispatchQueue.main.async { self.lastStatus = msg }
                onLog?("[GPX] \(msg)")
                return false
            }
            data = copied
        }

        let delegate = GPXParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()

        var coords = delegate.trackPoints
        var sourceKind = "trkpt"
        if coords.count < 2 && delegate.routePoints.count >= 2 {
            coords = delegate.routePoints
            sourceKind = "rtept"
        } else if coords.count < 2 && delegate.waypoints.count >= 2 {
            coords = delegate.waypoints
            sourceKind = "wpt"
        }

        guard coords.count >= 2 else {
            let errDetail = parser.parserError?.localizedDescription ?? "sin puntos trkpt/rtept/wpt"
            let msg = "GPX no válido (\(url.lastPathComponent)): \(errDetail)"
            DispatchQueue.main.async { self.lastStatus = msg }
            onLog?("[GPX] Error parse=\(ok) trk=\(delegate.trackPoints.count) rte=\(delegate.routePoints.count) wpt=\(delegate.waypoints.count) \(errDetail)")
            return false
        }

        if coords.count > 1500 {
            let strideVal = max(2, coords.count / 1200)
            var reduced: [CLLocationCoordinate2D] = []
            for (idx, pt) in coords.enumerated() where idx == 0 || idx == coords.count - 1 || idx % strideVal == 0 {
                reduced.append(pt)
            }
            coords = reduced
        }

        var totalDist = 0.0
        for i in 1..<coords.count {
            let a = CLLocation(latitude: coords[i - 1].latitude, longitude: coords[i - 1].longitude)
            let b = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
            totalDist += a.distance(from: b)
        }

        let name = delegate.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? url.deletingPathExtension().lastPathComponent : name
        let previewCenter = coords[min(coords.count - 1, coords.count / 2)]
        let distKm = String(format: "%.1f km", totalDist / 1000.0)

        DispatchQueue.main.async {
            self.destinationName = displayName
            self.routeCoordinates = coords
            self.steps = []
            self.currentStepIndex = 0
            self.distanceToNextTurn = 0
            self.remainingDistance = totalDist
            self.remainingDuration = totalDist / 16.6
            self.isGPXRoute = true
            self.routePreviewCenter = previewCenter
            self.previewRouteOnMap = true // Mostrar inmediatamente la ruta GPX cargada
            self.lastAnnouncedKey = ""
            self.lastStatus = "GPX cargado: \(displayName) · \(distKm) (\(coords.count) pts)"
            self.speak("Ruta GPX cargada: \(displayName)")
        }
        onLog?("[GPX] OK (\(sourceKind)): \(displayName) · \(distKm) · \(coords.count) pts")
        return true
    }

    public func clearRoute() {
        DispatchQueue.main.async {
            self.destinationName = ""
            self.routeCoordinates = []
            self.steps = []
            self.currentStepIndex = 0
            self.distanceToNextTurn = 0
            self.remainingDistance = 0
            self.remainingDuration = 0
            self.isGPXRoute = false
            self.routePreviewCenter = nil
            self.previewRouteOnMap = false
            self.lastAnnouncedKey = ""
            self.lastStatus = ""
        }
    }

    public func updateProgress(with location: CLLocation) {
        updateSearchCenter(location)

        if steps.isEmpty {
            guard routeCoordinates.count >= 2 else { return }
            var bestIdx = 0
            var bestDist = Double.greatestFiniteMagnitude
            let step = max(1, routeCoordinates.count / 120)
            var i = 0
            while i < routeCoordinates.count {
                let d = location.distance(from: CLLocation(latitude: routeCoordinates[i].latitude, longitude: routeCoordinates[i].longitude))
                if d < bestDist {
                    bestDist = d
                    bestIdx = i
                }
                i += step
            }
            var rem = 0.0
            if bestIdx < routeCoordinates.count - 1 {
                for j in (bestIdx + 1)..<routeCoordinates.count {
                    let a = CLLocation(latitude: routeCoordinates[j - 1].latitude, longitude: routeCoordinates[j - 1].longitude)
                    let b = CLLocation(latitude: routeCoordinates[j].latitude, longitude: routeCoordinates[j].longitude)
                    rem += a.distance(from: b)
                }
            }
            DispatchQueue.main.async {
                self.remainingDistance = rem
            }
            return
        }

        var idx = currentStepIndex
        while idx < steps.count - 1 {
            let stepLoc = CLLocation(latitude: steps[idx].location.latitude, longitude: steps[idx].location.longitude)
            if location.distance(from: stepLoc) < 28 {
                idx += 1
            } else {
                break
            }
        }

        let targetStep = steps[min(idx, steps.count - 1)]
        let targetLoc = CLLocation(latitude: targetStep.location.latitude, longitude: targetStep.location.longitude)
        let distToTurn = location.distance(from: targetLoc)

        var remDist = distToTurn
        var remDur = 0.0
        if idx < steps.count {
            for s in steps[idx...] {
                remDist += s.distanceMeters
                remDur += s.distanceMeters / 13.8
            }
        }

        DispatchQueue.main.async {
            self.currentStepIndex = idx
            self.distanceToNextTurn = distToTurn
            self.remainingDistance = max(0, remDist)
            self.remainingDuration = max(0, remDur)
        }

        if distToTurn < 200 {
            let key = "\(idx)_200"
            if lastAnnouncedKey != key {
                lastAnnouncedKey = key
                let meters = Int((distToTurn / 10).rounded() * 10)
                speak("En \(max(20, meters)) metros, \(targetStep.instruction)")
            }
        } else if distToTurn < 500 && distToTurn > 350 {
            let key = "\(idx)_500"
            if lastAnnouncedKey != key {
                lastAnnouncedKey = key
                speak("En 400 metros, \(targetStep.instruction)")
            }
        }
    }

    private func speak(_ text: String) {
        guard voiceGuidanceEnabled else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "es-ES")
        utterance.rate = 0.52
        synthesizer.speak(utterance)
    }
}

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    var trackPoints: [CLLocationCoordinate2D] = []
    var routePoints: [CLLocationCoordinate2D] = []
    var waypoints: [CLLocationCoordinate2D] = []
    var trackName: String = ""
    private var insideName = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        // Quitar prefijo de namespace XML si existe (ej. "gpx:trkpt" -> "trkpt")
        let localName = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if localName == "trkpt" || localName == "rtept" || localName == "wpt" {
            if let latStr = attributeDict["lat"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let lonStr = attributeDict["lon"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let lat = Double(latStr),
               let lon = Double(lonStr) {
                let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                if localName == "trkpt" {
                    trackPoints.append(coord)
                } else if localName == "rtept" {
                    routePoints.append(coord)
                } else {
                    waypoints.append(coord)
                }
            }
        } else if localName == "name" && trackName.isEmpty {
            insideName = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideName {
            trackName += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let localName = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if localName == "name" {
            insideName = false
        }
    }
}
