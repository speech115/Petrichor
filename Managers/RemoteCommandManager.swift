//
// RemoteCommandManager class
//
// Routes the system transport commands (Control Center, media keys, AirPlay
// remote) to Petrichor's playback and queue managers. The Now Playing info tile
// is published by the engine - see `PlaybackEngine.setNowPlayingMetadata`.
//
// Concurrency: MPRemoteCommandCenter invokes target handlers on the main
// thread (the canonical `MPRemoteCommand.addTarget(handler:)` sample reads
// player state and calls play() directly in the handler), and the returned
// status drives the enabled state of the Control Center buttons, so a no-op
// command (already playing, already paused) must return `.commandFailed`
// synchronously. `MainActor.assumeIsolated` turns that guarantee into a
// checked one.
//

import Combine
import Foundation
import MediaPlayer

class RemoteCommandManager {
    private var favoriteObservation: AnyCancellable?

    init() {
        setupRemoteCommandCenter()
    }

    /// The remote commands Petrichor handles. Single source of truth for remote
    /// command teardown and registration.
    private var managedCommands: [MPRemoteCommand] {
        let center = MPRemoteCommandCenter.shared()
        return [
            center.playCommand,
            center.pauseCommand,
            center.togglePlayPauseCommand,
            center.nextTrackCommand,
            center.previousTrackCommand,
            center.changePlaybackPositionCommand,
            center.likeCommand
        ]
    }

    // MARK: - Remote Command Center

    private func setupRemoteCommandCenter() {
        for command in managedCommands {
            command.removeTarget(nil)
        }
    }

    @MainActor
    func connectRemoteCommandCenter(audioPlayer: PlaybackManager, playlistManager: PlaylistManager) {
        let commandCenter = MPRemoteCommandCenter.shared()
        let routes: [(MPRemoteCommand, (MPRemoteCommandEvent) -> RemoteTransportCommand?)] = [
            (commandCenter.playCommand, { _ in .play }),
            (commandCenter.pauseCommand, { _ in .pause }),
            (commandCenter.togglePlayPauseCommand, { _ in .togglePlayPause }),
            (commandCenter.nextTrackCommand, { _ in .nextTrack }),
            (commandCenter.previousTrackCommand, { _ in .previousTrack }),
            (commandCenter.changePlaybackPositionCommand, { event in
                (event as? MPChangePlaybackPositionCommandEvent).map { .changePosition($0.positionTime) }
            })
        ]
        for (command, makeCommand) in routes {
            command.addTarget { [weak audioPlayer, weak playlistManager] event in
                guard let audioPlayer, let playlistManager, let transport = makeCommand(event) else {
                    return .commandFailed
                }
                return MainActor.assumeIsolated {
                    Self.perform(transport, playback: audioPlayer, playlists: playlistManager)
                }
            }
        }
        connectFavoriteCommand(audioPlayer: audioPlayer, playlistManager: playlistManager)
    }

    /// The star on the lock screen. The system draws it from the command's own
    /// state, so that follows the current track wherever it was starred.
    @MainActor
    private func connectFavoriteCommand(audioPlayer: PlaybackManager, playlistManager: PlaylistManager) {
        let command = MPRemoteCommandCenter.shared().likeCommand
        command.localizedTitle = String(localized: "Favorite")
        command.addTarget { [weak audioPlayer, weak playlistManager] _ in
            guard let audioPlayer, let playlistManager else { return .commandFailed }
            return MainActor.assumeIsolated {
                Self.toggleFavorite(playback: audioPlayer, playlists: playlistManager)
            }
        }
        favoriteObservation = audioPlayer.$currentTrack
            .map { $0?.isFavorite }
            .removeDuplicates()
            .sink { isFavorite in
                command.isEnabled = isFavorite != nil
                command.isActive = isFavorite ?? false
            }
    }

    @MainActor
    static func toggleFavorite(playback: PlaybackManager, playlists: PlaylistManager) -> MPRemoteCommandHandlerStatus {
        guard let track = playback.currentTrack else { return .noActionableNowPlayingItem }
        playlists.toggleFavorite(for: track)
        return .success
    }

    /// Runs one system transport command. Separate from the registration so a
    /// test can drive exactly what a lock-screen button does.
    @MainActor
    static func perform(
        _ command: RemoteTransportCommand,
        playback: PlaybackManager,
        playlists: PlaylistManager
    ) -> MPRemoteCommandHandlerStatus {
        // Decided on the engine's live state (`isPlaybackOn`), not the cached
        // `isPlaying`: a lock-screen Pause that read a stale cache returned
        // `.commandFailed` and left the music playing. A no-op Play/Pause
        // still returns `.commandFailed`, which keeps the system's button
        // state honest.
        Logger.info("Remote command: \(command), playback on: \(playback.isPlaybackOn)")
        switch command {
        case .play:
            return performPlay(playback: playback)
        case .pause:
            return performPause(playback: playback)
        case .togglePlayPause:
            playback.togglePlayPause()
        case .nextTrack:
            playlists.playNextTrack()
        case .previousTrack:
            playlists.playPreviousTrack()
        case .changePosition(let position):
            playback.seekTo(time: position)
        }
        return .success
    }

    @MainActor
    private static func performPlay(playback: PlaybackManager) -> MPRemoteCommandHandlerStatus {
        guard !playback.isPlaybackOn else {
            playback.healTransportState()
            return .commandFailed
        }
        playback.play()
        return .success
    }

    @MainActor
    private static func performPause(playback: PlaybackManager) -> MPRemoteCommandHandlerStatus {
        guard playback.isPlaybackOn else {
            playback.healTransportState()
            return .commandFailed
        }
        playback.pause()
        return .success
    }
}

/// The system transport commands Petrichor handles.
enum RemoteTransportCommand: Equatable {
    case play
    case pause
    case togglePlayPause
    case nextTrack
    case previousTrack
    case changePosition(Double)
}
