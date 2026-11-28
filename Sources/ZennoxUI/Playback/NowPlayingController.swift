#if canImport(SwiftUI) && canImport(MediaPlayer)
import Foundation
import MediaPlayer
import ZennoxCore

/// Publishes the current song to the system (macOS Now Playing widget and media keys, iOS lock
/// screen and Control Center, AirPods/Bluetooth buttons) and routes their commands to the player.
@MainActor
final class NowPlayingController {
    private weak var player: PlayerModel?
    private var targets: [(MPRemoteCommand, Any)] = []

    init(player: PlayerModel) {
        self.player = player
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { $0.resume() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        add(center.nextTrackCommand) { $0.next() }
        add(center.previousTrackCommand) { $0.previous() }
        let seek = center.changePlaybackPositionCommand
        seek.isEnabled = true
        let token = seek.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor in self?.player?.seek(to: time) }
            return .success
        }
        targets.append((seek, token))
    }

    /// Commands arrive on the main thread, but hop explicitly so the player is only touched there.
    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerModel) -> Void) {
        command.isEnabled = true
        let token = command.addTarget { [weak self] _ in
            Task { @MainActor in
                if let player = self?.player { action(player) }
            }
            return .success
        }
        targets.append((command, token))
    }

    /// Call on track change, play/pause, seek and rate change. The system advances the elapsed
    /// time itself from the rate, so this is not needed on every position tick.
    func update(track: TrackRow?, isPlaying: Bool, position: Double, duration: Double, rate: Float) {
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = track.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }
}
#endif
