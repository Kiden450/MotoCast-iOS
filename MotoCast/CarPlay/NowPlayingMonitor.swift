import Foundation
import MediaPlayer

public struct NowPlayingInfo: Equatable {
    public var title: String
    public var artist: String
    public var isPlaying: Bool

    public static let empty = NowPlayingInfo(title: "Sin reproducción", artist: "", isPlaying: false)
}

/// Lee la canción en reproducción del sistema (`MPMusicPlayerController.systemMusicPlayer`)
/// para mostrarla en la barra inferior compacta del modo CarPlay.
public final class NowPlayingMonitor: ObservableObject {
    @Published public private(set) var current: NowPlayingInfo = .empty

    private let player = MPMusicPlayerController.systemMusicPlayer

    public init() {
        refresh()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUpdate),
            name: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUpdate),
            name: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: player
        )
        player.beginGeneratingPlaybackNotifications()
    }

    deinit {
        player.endGeneratingPlaybackNotifications()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleUpdate() {
        DispatchQueue.main.async {
            self.refresh()
        }
    }

    public func refresh() {
        let isPlaying = (player.playbackState == .playing)
        if let item = player.nowPlayingItem,
           let title = item.title, !title.isEmpty {
            let artist = item.artist ?? ""
            current = NowPlayingInfo(title: title, artist: artist, isPlaying: isPlaying)
        } else {
            current = .empty
        }
    }

    public func togglePlayPause() {
        if player.playbackState == .playing {
            player.pause()
        } else {
            player.play()
        }
        refresh()
    }

    public func nextTrack() {
        player.skipToNextItem()
        refresh()
    }
}
