import SwiftUI
import Combine

@main
struct MotoCastApp: App {
    @StateObject private var store = MotoCastStore()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    store.handleIncomingFile(url)
                }
        }
    }
}

/// Estado global que coordina descubrimiento, RideDaemon, servidor ReplayKit y modo CarPlay.
@MainActor
public final class MotoCastStore: ObservableObject {
    @Published public var config: StreamConfig {
        didSet {
            config.save()
            pushUpdatedConfigToPipelines()
        }
    }
    @Published public var isBlackoutActive = false
    @Published public var activeEncoderText: String = ActiveEncoderKind.idle.rawValue

    public let discovery = EasyConnDiscovery()
    public let daemon = RideDaemonManager()
    public let loopback = LoopbackFrameServer()
    public let keepAlive = BackgroundKeepAlive()
    public let navigation = NavigationManager()
    public let nowPlaying = NowPlayingMonitor()
    public let carPlay: CarPlaySessionController

    public var extensionInfo: String = ""
    private var cancellables = Set<AnyCancellable>()

    public init() {
        let saved = StreamConfig.load()
        self.config = saved
        self.carPlay = CarPlaySessionController(
            keepAlive: keepAlive,
            navigation: navigation,
            nowPlaying: nowPlaying
        )
        self.extensionInfo = BroadcastExtensionDetector.describe()
        self.daemon.updateSnapshotContext(config: saved, activeEncoder: self.activeEncoderText, extensionInfo: self.extensionInfo)

        wireCallbacks()
        forwardNestedChanges()
        setupLifecycleObservers()
        loopback.start()
    }

    private func forwardNestedChanges() {
        discovery.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        daemon.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        loopback.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        keepAlive.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        navigation.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        nowPlaying.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        carPlay.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    private func wireCallbacks() {
        let daemonRef = daemon
        let loopbackRef = loopback
        let carPlayRef = carPlay

        discovery.onLog = { [weak daemonRef] msg in
            daemonRef?.appendLog(msg)
        }
        loopback.onLog = { [weak daemonRef] msg in
            daemonRef?.appendLog(msg)
        }
        keepAlive.onLog = { [weak daemonRef] msg in
            daemonRef?.appendLog(msg)
        }
        navigation.onLog = { [weak daemonRef] msg in
            daemonRef?.appendLog(msg)
        }

        loopback.configProvider = { [weak self] in
            self?.makeMirrorHandshakeConfig() ?? MirrorHandshakeConfig(
                width: 480, height: 800, fps: 30, bitrateBps: 4_500_000,
                scaleMode: .stretch, rotation: .deg0, margins: EdgeMargins(),
                useBaselineProfile: false
            )
        }

        loopback.onVideoFrame = { [weak daemonRef, weak carPlayRef] annexB in
            // Si llega vídeo de ReplayKit mientras CarPlay estaba activo, priorizar ReplayKit
            if let cp = carPlayRef, cp.isRunning {
                DispatchQueue.main.async {
                    cp.stop()
                }
            }
            daemonRef?.pushH264Frame(annexB, source: "mirror")
        }

        daemon.onKeyframeRequested = { [weak loopbackRef, weak carPlayRef] in
            loopbackRef?.sendKeyframeRequest()
            carPlayRef?.requestKeyframe()
        }

        daemon.onGeometryNegotiated = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.pushUpdatedConfigToPipelines()
            }
        }

        carPlay.onEncodedFrame = { [weak daemonRef] annexB in
            daemonRef?.pushH264Frame(annexB, source: "carplay")
        }
        carPlay.onEncoderChanged = { [weak self] kind in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.activeEncoderText = kind.rawValue
                self.daemon.updateSnapshotContext(config: self.config, activeEncoder: kind.rawValue, extensionInfo: self.extensionInfo)
            }
        }
        carPlay.onLog = { [weak daemonRef] msg in
            daemonRef?.appendLog(msg)
        }
        carPlay.updateConfig(config, negotiatedWidth: 0, negotiatedHeight: 0)
    }

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.carPlay.isRunning else { return }
            self.carPlay.setBackgroundMode(true)
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.carPlay.setBackgroundMode(false)
        }
    }

    public func makeMirrorHandshakeConfig() -> MirrorHandshakeConfig {
        let size = config.effectiveCanvasSize(
            negotiatedWidth: daemon.negotiatedWidth,
            negotiatedHeight: daemon.negotiatedHeight
        )
        return MirrorHandshakeConfig(
            width: size.width,
            height: size.height,
            fps: config.mirrorFPS,
            bitrateBps: Int(config.bitrateMbps * 1_000_000),
            scaleMode: config.scaleMode,
            rotation: config.rotation,
            margins: config.margins,
            useBaselineProfile: config.useBaselineProfile
        )
    }

    public func handleIncomingFile(_ url: URL) {
        if navigation.importGPX(from: url) {
            if config.mapZoom > 14 {
                config.mapZoom = 13
            }
            if !carPlay.isRunning {
                toggleCarPlay()
            }
        }
    }

    public func pushUpdatedConfigToPipelines() {
        daemon.updateSnapshotContext(config: config, activeEncoder: activeEncoderText, extensionInfo: extensionInfo)
        let handshake = makeMirrorHandshakeConfig()
        loopback.sendConfigUpdate(handshake)
        carPlay.updateConfig(
            config,
            negotiatedWidth: daemon.negotiatedWidth,
            negotiatedHeight: daemon.negotiatedHeight
        )
    }

    public func connect(to bike: DiscoveredBike) {
        daemon.connect(to: bike, targetFPS: max(config.mirrorFPS, config.carPlayFPS))
        keepAlive.start()
        loopback.start()
    }

    public func connectManual() {
        let ip = config.manualHostIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return }
        let port = config.manualHostPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let pkg = config.manualPackageName.trimmingCharacters(in: .whitespacesAndNewlines)
        let bike = DiscoveredBike(
            ip: ip,
            port: port.isEmpty ? "10930" : port,
            packageName: pkg,
            source: "Manual"
        )
        connect(to: bike)
    }

    public func disconnect() {
        carPlay.stop()
        daemon.disconnect()
        keepAlive.stop()
    }

    public func toggleCarPlay() {
        if carPlay.isRunning {
            carPlay.stop()
            activeEncoderText = ActiveEncoderKind.idle.rawValue
        } else {
            keepAlive.start()
            carPlay.updateConfig(
                config,
                negotiatedWidth: daemon.negotiatedWidth,
                negotiatedHeight: daemon.negotiatedHeight
            )
            carPlay.start()
        }
    }

    public func applyQJMotorVerticalPreset() {
        config.scaleMode = .stretch
        config.resolutionPreset = .auto
        config.rotation = .deg0
        config.aspectCompensation = 1.0
        config.margins = EdgeMargins()
        config.mapStyle = .streetDark
    }
}
