import Foundation
import CoreLocation
import AVFoundation

public struct SearchDestination: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let coordinate: CLLocationCoordinate2D

    public static func == (lhs: SearchDestination, rhs: SearchDestination) -> Bool {
        lhs.id == rhs.id
    }
}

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
}

/// Búsqueda de direcciones (Photon / OpenStreetMap), cálculo de rutas (OSRM)
/// y guía por voz en español (`AVSpeechSynthesizer`) compatible con pantalla apagada.
public final class NavigationManager: ObservableObject {
    @Published public var searchQuery: String = ""
    @Published public private(set) var searchResults: [SearchDestination] = []
    @Published public private(set) var isSearching = false
    @Published public private(set) var destinationName: String = ""
    @Published public private(set) var routeCoordinates: [CLLocationCoordinate2D] = []
    @Published public private(set) var steps: [RouteStep] = []
    @Published public private(set) var currentStepIndex: Int = 0
    @Published public private(set) var distanceToNextTurn: Double = 0
    @Published public private(set) var remainingDistance: Double = 0
    @Published public private(set) var remainingDuration: Double = 0
    @Published public private(set) var lastStatus: String = ""

    public var onLog: ((String) -> Void)?
    public var voiceGuidanceEnabled: Bool = true

    private let synthesizer = AVSpeechSynthesizer()
    private var lastAnnouncedKey: String = ""
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.httpAdditionalHeaders = ["User-Agent": "MotoCast-iOS/0.1"]
        return URLSession(configuration: cfg)
    }()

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
            remainingDurationSeconds: remainingDuration
        )
    }

    public func search(query: String, near location: CLLocation?) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            DispatchQueue.main.async { self.searchResults = [] }
            return
        }

        var comps = URLComponents(string: "https://photon.komoot.io/api/")!
        var items = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "lang", value: "es")
        ]
        if let loc = location {
            items.append(URLQueryItem(name: "lat", value: String(loc.coordinate.latitude)))
            items.append(URLQueryItem(name: "lon", value: String(loc.coordinate.longitude)))
        }
        comps.queryItems = items

        guard let url = comps.url else { return }
        DispatchQueue.main.async {
            self.isSearching = true
            self.lastStatus = "Buscando destino..."
        }

        session.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }
            DispatchQueue.main.async { self.isSearching = false }
            if let error = error {
                self.onLog?("[Nav] Error búsqueda: \(error.localizedDescription)")
                DispatchQueue.main.async { self.lastStatus = "Sin conexión para buscar" }
                return
            }
            guard let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let features = root["features"] as? [[String: Any]] else {
                DispatchQueue.main.async { self.searchResults = [] }
                return
            }

            var parsed: [SearchDestination] = []
            for f in features {
                guard let geom = f["geometry"] as? [String: Any],
                      let coords = geom["coordinates"] as? [Double],
                      coords.count >= 2,
                      let props = f["properties"] as? [String: Any] else { continue }
                let name = (props["name"] as? String) ?? (props["street"] as? String) ?? "Ubicación"
                let parts = [props["street"] as? String, props["city"] as? String, props["state"] as? String]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty && $0 != name }
                parsed.append(SearchDestination(
                    title: name,
                    subtitle: parts.joined(separator: ", "),
                    coordinate: CLLocationCoordinate2D(latitude: coords[1], longitude: coords[0])
                ))
            }
            DispatchQueue.main.async {
                self.searchResults = parsed
                self.lastStatus = parsed.isEmpty ? "Sin resultados" : "\(parsed.count) resultado(s)"
            }
        }.resume()
    }

    public func calculateRoute(from origin: CLLocationCoordinate2D, to destination: SearchDestination) {
        let urlStr = "https://router.project-osrm.org/route/v1/driving/\(origin.longitude),\(origin.latitude);\(destination.coordinate.longitude),\(destination.coordinate.latitude)?overview=full&geometries=geojson&steps=true"
        guard let url = URL(string: urlStr) else { return }

        DispatchQueue.main.async {
            self.lastStatus = "Calculando ruta..."
            self.searchResults = []
        }
        onLog?("[Nav] Calculando ruta hacia \(destination.title)")

        session.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }
            if let error = error {
                self.onLog?("[Nav] Error OSRM: \(error.localizedDescription)")
                DispatchQueue.main.async { self.lastStatus = "Error al calcular ruta" }
                return
            }
            guard let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let routes = root["routes"] as? [[String: Any]],
                  let first = routes.first,
                  let geom = first["geometry"] as? [String: Any],
                  let coordsArr = geom["coordinates"] as? [[Double]] else {
                DispatchQueue.main.async { self.lastStatus = "No se encontró ruta" }
                return
            }

            let coords = coordsArr.compactMap { pair -> CLLocationCoordinate2D? in
                guard pair.count >= 2 else { return nil }
                return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
            }
            let totalDist = (first["distance"] as? Double) ?? 0
            let totalDur = (first["duration"] as? Double) ?? 0

            var parsedSteps: [RouteStep] = []
            if let legs = first["legs"] as? [[String: Any]] {
                for leg in legs {
                    if let rawSteps = leg["steps"] as? [[String: Any]] {
                        for st in rawSteps {
                            let name = (st["name"] as? String) ?? ""
                            let dist = (st["distance"] as? Double) ?? 0
                            let man = st["maneuver"] as? [String: Any]
                            let type = (man?["type"] as? String) ?? "continue"
                            let mod = (man?["modifier"] as? String) ?? ""
                            let locArr = man?["location"] as? [Double]
                            let coord: CLLocationCoordinate2D
                            if let la = locArr, la.count >= 2 {
                                coord = CLLocationCoordinate2D(latitude: la[1], longitude: la[0])
                            } else {
                                coord = destination.coordinate
                            }
                            parsedSteps.append(RouteStep(
                                instruction: Self.spanishInstruction(type: type, modifier: mod, street: name),
                                streetName: name,
                                distanceMeters: dist,
                                maneuverType: type,
                                modifier: mod,
                                location: coord
                            ))
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                self.destinationName = destination.title
                self.routeCoordinates = coords
                self.steps = parsedSteps
                self.currentStepIndex = parsedSteps.count > 1 ? 1 : 0
                self.remainingDistance = totalDist
                self.remainingDuration = totalDur
                self.distanceToNextTurn = parsedSteps.first?.distanceMeters ?? totalDist
                self.lastAnnouncedKey = ""
                self.lastStatus = "Ruta activa: \(destination.title)"
                self.speak("Ruta iniciada hacia \(destination.title)")
            }
        }.resume()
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
            self.lastAnnouncedKey = ""
            self.lastStatus = ""
        }
    }

    public func updateProgress(with location: CLLocation) {
        guard !steps.isEmpty else { return }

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
                remDur += s.distanceMeters / 13.8 // ~50 km/h medio urbano/carretera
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

    private static func spanishInstruction(type: String, modifier: String, street: String) -> String {
        let onStreet = street.isEmpty ? "" : " por \(street)"
        if type == "arrive" {
            return "Has llegado a tu destino"
        }
        if type == "depart" {
            return "Sal\(onStreet)"
        }
        if type == "roundabout" || type == "rotary" {
            return "En la rotonda, sal\(onStreet)"
        }
        switch modifier {
        case "left": return "Gira a la izquierda\(onStreet)"
        case "slight left": return "Mantente a la izquierda\(onStreet)"
        case "sharp left": return "Giro cerrado a la izquierda\(onStreet)"
        case "right": return "Gira a la derecha\(onStreet)"
        case "slight right": return "Mantente a la derecha\(onStreet)"
        case "sharp right": return "Giro cerrado a la derecha\(onStreet)"
        case "uturn": return "Da la vuelta\(onStreet)"
        default: return "Continúa recto\(onStreet)"
        }
    }
}
