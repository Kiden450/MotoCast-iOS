import SwiftUI
import CoreLocation

struct HomeView: View {
    @EnvironmentObject private var store: MotoCastStore
    @State private var showManualConnect = false
    @State private var showExtensionAlert = false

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
        }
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
                    Text("Proyecta todo tu iPhone estirado a pantalla completa, sin barras ni datos extra.")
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

                Text("Solo aparecerá MotoCast en el selector (como Carbit Ride).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
                    Text("Mapa completo + rutas + música, SIN velocímetro ni RPM. Sigue funcionando con el iPhone bloqueado.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Buscador de destino
            HStack(spacing: 8) {
                TextField(
                    "Buscar destino...",
                    text: Binding(
                        get: { store.navigation.searchQuery },
                        set: { store.navigation.searchQuery = $0 }
                    )
                )
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit {
                        store.navigation.search(query: store.navigation.searchQuery, near: store.keepAlive.lastLocation)
                    }
                Button {
                    store.navigation.search(query: store.navigation.searchQuery, near: store.keepAlive.lastLocation)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            if !store.navigation.searchResults.isEmpty {
                VStack(spacing: 6) {
                    ForEach(store.navigation.searchResults) { item in
                        Button {
                            let origin = store.keepAlive.lastLocation?.coordinate
                                ?? CLLocationCoordinate2D(latitude: 36.7113, longitude: -4.6305)
                            store.navigation.calculateRoute(from: origin, to: item)
                            if !store.carPlay.isRunning {
                                store.toggleCarPlay()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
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
                HStack {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                        .foregroundStyle(Color.emeraldAccent)
                    Text(store.navigation.destinationName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Button("Quitar ruta") {
                        store.navigation.clearRoute()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                }
                .padding(8)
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
                        Image(systemName: "moon.fill")
                            .font(.subheadline)
                        Text("OLED")
                            .font(.caption2.weight(.bold))
                    }
                    .frame(width: 64, height: 50)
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
