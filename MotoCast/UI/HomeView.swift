import SwiftUI
import CoreLocation
import UniformTypeIdentifiers

private struct QuickNavApp: Identifiable {
    let id: String
    let name: String
    let scheme: String
    let icon: String
}

private let quickNavApps: [QuickNavApp] = [
    QuickNavApp(id: "gmaps", name: "Google Maps", scheme: "comgooglemaps://", icon: "map"),
    QuickNavApp(id: "waze", name: "Waze", scheme: "waze://", icon: "location.north.circle"),
    QuickNavApp(id: "amaps", name: "Apple Maps", scheme: "maps://", icon: "map.circle"),
    QuickNavApp(id: "osmand", name: "OsmAnd", scheme: "osmandmaps://", icon: "signpost.right"),
    QuickNavApp(id: "dmd2", name: "DMD2", scheme: "dmd2://", icon: "mountain.2"),
    QuickNavApp(id: "wikiloc", name: "Wikiloc", scheme: "wikiloc://", icon: "point.topleft.down.curvedto.point.bottomright.up")
]

struct HomeView: View {
    @EnvironmentObject private var store: MotoCastStore
    @State private var showManualConnect = false
    @State private var showExtensionAlert = false
    @State private var showGPXImporter = false
    @State private var showTouchLockGuide = false

    private var detectedExtensionID: String? {
        BroadcastExtensionDetector.findBroadcastExtensionBundleID()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    connectionCard
                    mirrorModeCard
                    carPlayModeCard
                }
                .padding()
            }
            .background(Color.bgDark.ignoresSafeArea())
            .navigationTitle("MotoCast")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    statusPill
                }
            }
            .alert("Extensión ReplayKit no encontrada", isPresented: $showExtensionAlert) {
                Button("Entendido", role: .cancel) {}
            } message: {
                Text("AltStore ha omitido la extensión de compartir pantalla al instalar la app.\n\nReinstala MotoCast-iOS.ipa en AltStore Classic y cuando pregunte, pulsa «Keep App Extensions / Mantener extensiones».")
            }
            .fileImporter(
                isPresented: $showGPXImporter,
                allowedContentTypes: gpxContentTypes,
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    store.handleIncomingFile(url)
                }
            }
            .sheet(isPresented: $showTouchLockGuide) {
                TouchLockGuideSheet()
            }
        }
    }

    private var gpxContentTypes: [UTType] {
        var types: [UTType] = []
        if let gpxType = UTType("com.topografix.gpx") {
            types.append(gpxType)
        }
        if let gpxExt = UTType(filenameExtension: "gpx") {
            types.append(gpxExt)
        }
        types.append(contentsOf: [.xml, .item])
        return types
    }

    // MARK: - Connection Card

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Conexión con la moto", systemImage: "wifi")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                if store.daemon.phase == .connected {
                    Button("Desconectar") {
                        store.disconnect()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                }
            }

            Text("1. Únete al Wi-Fi de tu QJMotor SRT 450 RX en Ajustes.\n2. Pulsa buscar y conecta.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.daemon.phase == .connected, let bike = store.daemon.connectedBike {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.emeraldAccent)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(bike.ip):\(bike.port)")
                            .font(.subheadline.monospaced().weight(.semibold))
                            .foregroundStyle(.white)
                        Text(resolutionSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Int(store.daemon.currentFPS.rounded())) fps")
                        .font(.caption.monospaced().weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.emeraldAccent.opacity(0.18))
                        .foregroundStyle(Color.emeraldAccent)
                        .clipShape(Capsule())
                }
                .padding(10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                HStack(spacing: 10) {
                    Button {
                        store.discovery.startDiscovery()
                    } label: {
                        HStack {
                            if store.discovery.isSearching {
                                ProgressView().tint(.black).scaleEffect(0.85)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(store.discovery.isSearching ? "Buscando..." : "Buscar moto")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.emeraldAccent)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    Button {
                        showManualConnect.toggle()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.headline)
                            .frame(width: 46, height: 46)
                            .background(Color.white.opacity(0.08))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }

                Text(store.discovery.statusText)
                    .font(.caption)
                    .foregroundStyle(store.daemon.phase == .error ? .red : .secondary)

                if !store.daemon.lastError.isEmpty {
                    Text(store.daemon.lastError)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.red)
                }

                if store.daemon.isAutoReconnecting {
                    HStack(spacing: 8) {
                        ProgressView().tint(.orange).scaleEffect(0.8)
                        Text("Reconectando automáticamente (\(store.daemon.reconnectAttempt)/10)...")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Cancelar") {
                            store.disconnect()
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                ForEach(store.discovery.bikes) { bike in
                    Button {
                        store.connect(to: bike)
                    } label: {
                        HStack {
                            Image(systemName: "motorcycle")
                                .foregroundStyle(Color.emeraldAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(bike.ip):\(bike.port)")
                                    .font(.subheadline.monospaced().weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("\(bike.source) · \(bike.packageName)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("Conectar")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.emeraldAccent)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }

                if showManualConnect {
                    VStack(spacing: 8) {
                        TextField("IP de la moto (ej. 192.168.49.1)", text: $store.config.manualHostIP)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 8) {
                            TextField("Puerto (10930)", text: $store.config.manualHostPort)
                                .keyboardType(.numberPad)
                                .textFieldStyle(.roundedBorder)
                            Button("Conectar") {
                                store.connectManual()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.emeraldAccent)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding()
        .background(Color.cardDark)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.cardBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Mode 1: Screen Sharing

    private var mirrorModeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(Color.skyAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modo 1 · Compartir pantalla")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Usa Waze, Google Maps, OsmAnd, DMD2… estirados a pantalla completa.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(store.loopback.isBroadcastConnected ? Color.emeraldAccent : Color.gray)
                    .frame(width: 8, height: 8)
                Text(store.loopback.broadcastStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(store.config.scaleMode.shortName)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.skyAccent.opacity(0.18))
                    .foregroundStyle(Color.skyAccent)
                    .clipShape(Capsule())
            }

            if let extID = detectedExtensionID {
                ZStack {
                    HStack {
                        Image(systemName: store.loopback.isBroadcastConnected ? "stop.circle.fill" : "play.circle.fill")
                        Text(store.loopback.isBroadcastConnected ? "Detener pantalla compartida" : "Empezar a compartir pantalla")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(store.loopback.isBroadcastConnected ? Color.red.opacity(0.85) : Color.skyAccent)
                    .foregroundStyle(store.loopback.isBroadcastConnected ? .white : .black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                    BroadcastPickerView(preferredExtension: extID)
                        .frame(maxWidth: .infinity, maxHeight: 52)
                }
                .frame(height: 52)
            } else {
                Button {
                    showExtensionAlert = true
                } label: {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Extensión ReplayKit no instalada")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color.orange.opacity(0.2))
                    .foregroundStyle(.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }

            // Accesos rápidos a apps de navegación (para saltar en 1 toque tras compartir pantalla)
            VStack(alignment: .leading, spacing: 6) {
                Text("Abrir app de navegación:")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickNavApps) { app in
                            Button {
                                openExternalNavApp(app)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: app.icon)
                                        .font(.caption)
                                    Text(app.name)
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.08))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                            }
                        }
                    }
                }
            }

            Button {
                showTouchLockGuide = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(Color.emeraldAccent)
                    Text("Bloquear táctil en Waze / Maps (Acceso Guiado)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding()
        .background(Color.cardDark)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.cardBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Mode 2: CarPlay Screen-Off

    private var carPlayModeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "map.fill")
                    .font(.title3)
                    .foregroundStyle(Color.emeraldAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modo 2 · CarPlay (pantalla apagada)")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Mapa propio gratuito (ESRI/OSM/Trail) + rutas + GPX + música, SIN velocímetro.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.config.mapStyle.shortName)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.emeraldAccent.opacity(0.18))
                    .foregroundStyle(Color.emeraldAccent)
                    .clipShape(Capsule())
            }

            // Buscador de destino + botón importar GPX
            HStack(spacing: 8) {
                TextField(
                    "Buscar destino (Apple Maps)...",
                    text: Binding(
                        get: { store.navigation.searchQuery },
                        set: { store.navigation.searchQuery = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .submitLabel(.search)
                .onSubmit {
                    let origin = store.keepAlive.lastLocation?.coordinate
                        ?? CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
                    store.navigation.searchAndRouteFirst(query: store.navigation.searchQuery, from: origin)
                    if store.config.mapZoom > 16 { store.config.mapZoom = 15 }
                    if !store.carPlay.isRunning { store.toggleCarPlay() }
                }

                Button {
                    let origin = store.keepAlive.lastLocation?.coordinate
                        ?? CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
                    store.navigation.searchAndRouteFirst(query: store.navigation.searchQuery, from: origin)
                    if store.config.mapZoom > 16 { store.config.mapZoom = 15 }
                    if !store.carPlay.isRunning { store.toggleCarPlay() }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    showGPXImporter = true
                } label: {
                    Text("GPX")
                        .font(.caption.weight(.bold))
                        .frame(height: 36)
                        .padding(.horizontal, 10)
                        .background(Color.emeraldAccent.opacity(0.2))
                        .foregroundStyle(Color.emeraldAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            if !store.navigation.lastStatus.isEmpty {
                Text(store.navigation.lastStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !store.navigation.completions.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(store.navigation.completions.enumerated()), id: \.offset) { _, completion in
                        Button {
                            let origin = store.keepAlive.lastLocation?.coordinate
                                ?? CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
                            store.navigation.selectCompletion(completion, from: origin)
                            if store.config.mapZoom > 16 { store.config.mapZoom = 15 }
                            if !store.carPlay.isRunning {
                                store.toggleCarPlay()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(completion.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                if !completion.subtitle.isEmpty {
                                    Text(completion.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }

            if store.navigation.hasActiveRoute {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: store.navigation.isGPXRoute ? "point.topleft.down.curvedto.point.bottomright.up" : "arrow.triangle.turn.up.right.diamond.fill")
                            .foregroundStyle(Color.emeraldAccent)
                        Text(store.navigation.destinationName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f km", store.navigation.remainingDistance / 1000.0))
                            .font(.caption.monospaced().weight(.bold))
                            .foregroundStyle(Color.emeraldAccent)
                    }

                    HStack(spacing: 8) {
                        Button {
                            store.navigation.previewRouteOnMap.toggle()
                        } label: {
                            Text(store.navigation.previewRouteOnMap ? "Seguir GPS" : "Ver ruta")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.12))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }

                        if store.navigation.isGPXRoute {
                            Button {
                                let origin = store.keepAlive.lastLocation?.coordinate
                                    ?? CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
                                store.navigation.navigateToGPXStart(from: origin)
                            } label: {
                                Text("Ir al inicio")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.emeraldAccent.opacity(0.22))
                                    .foregroundStyle(Color.emeraldAccent)
                                    .clipShape(Capsule())
                            }
                        }

                        Spacer()

                        Button("Quitar") {
                            store.navigation.clearRoute()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .background(Color.emeraldAccent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            // Vista previa compacta + controles rápidos de zoom
            if let preview = store.carPlay.previewImage, store.carPlay.isRunning {
                ZStack(alignment: .bottomTrailing) {
                    Image(uiImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 220)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    HStack(spacing: 8) {
                        Button {
                            store.config.mapZoom = max(12, store.config.mapZoom - 1)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                                .padding(8)
                                .background(Color.black.opacity(0.7))
                                .clipShape(Circle())
                        }
                        Button {
                            store.config.mapZoom = min(18, store.config.mapZoom + 1)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                                .padding(8)
                                .background(Color.black.opacity(0.7))
                                .clipShape(Circle())
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(8)
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.toggleCarPlay()
                } label: {
                    HStack {
                        Image(systemName: store.carPlay.isRunning ? "stop.fill" : "play.fill")
                        Text(store.carPlay.isRunning ? "Detener CarPlay" : "Iniciar CarPlay")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(store.carPlay.isRunning ? Color.red.opacity(0.85) : Color.emeraldAccent)
                    .foregroundStyle(store.carPlay.isRunning ? .white : .black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }

                Button {
                    store.isBlackoutActive = true
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "lock.fill")
                            .font(.subheadline)
                        Text("Candado")
                            .font(.caption2.weight(.bold))
                    }
                    .frame(width: 72, height: 50)
                    .background(Color.white.opacity(0.1))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }

            HStack {
                Text("Codificador: \(store.activeEncoderText)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Zoom \(store.config.mapZoom)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color.cardDark)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.cardBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func openExternalNavApp(_ app: QuickNavApp) {
        guard let url = URL(string: app.scheme) else { return }
        if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else {
            store.daemon.appendLog("App de navegación no instalada: \(app.name) (\(app.scheme))")
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(store.daemon.phase.rawValue)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(statusColor.opacity(0.15))
        .clipShape(Capsule())
    }

    private var statusColor: Color {
        switch store.daemon.phase {
        case .connected: return .emeraldAccent
        case .connecting: return .orange
        case .error: return .red
        case .disconnected: return .gray
        }
    }

    private var resolutionSummary: String {
        let eff = store.config.effectiveCanvasSize(
            negotiatedWidth: store.daemon.negotiatedWidth,
            negotiatedHeight: store.daemon.negotiatedHeight
        )
        if store.daemon.negotiatedWidth > 0 {
            return "TFT \(store.daemon.negotiatedWidth)×\(store.daemon.negotiatedHeight) · Salida \(eff.width)×\(eff.height)"
        }
        return "Salida \(eff.width)×\(eff.height) (esperando negociación)"
    }
}
