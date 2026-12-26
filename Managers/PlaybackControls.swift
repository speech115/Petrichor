import Foundation

extension PlaybackManager {
    /// `syncTransportState` for the progress tick, the foreground and no-op
    /// remote commands: logs and re-publishes only when the cache had drifted,
    /// which means an engine event went missing.
    func healTransportState() {
        let cached = isPlaying
        syncTransportState()
        guard cached != isPlaying else { return }
        Logger.warning("Play/pause state drifted from the engine (showed \(cached ? "playing" : "paused")); corrected")
        if let track = currentTrack, track.trackId != nil {
            publishNowPlayingMetadata(for: track)
        }
    }

    /// The app came to the foreground: the buttons and the lock-screen tile
    /// show what the engine does now, whatever happened in the background.
    func refreshAfterReturningToForeground() {
        healTransportState()
        syncProgressTimer()
        if audioPlayer.state == .playing {
            currentTime = audioPlayer.currentPlaybackProgress
        }
    }

    func stop() {
        cancelDeferredQueueStart()
        haltPlayback()
        restoredPosition = 0
        Logger.info("Playback stopped")
    }

    /// Quiets the engine for a clean quit. Save state BEFORE calling: audioPlayer.stop()
    /// queues a .userAction finish that zeroes currentTime, so a later save may persist
    /// position 0. Track state is left intact so a stray later save can't wipe it entirely.
    func stopGracefully() {
        cancelDeferredQueueStart()
        audioPlayer.stop()
        isPlaying = false
        pendingStart = .none
        syncProgressTimer()
        Logger.info("Playback stopped gracefully")
    }

    /// The shared teardown behind both stop flavors.
    private func haltPlayback() {
        audioPlayer.stop()
        currentTrack = nil
        currentFullTrack = nil
        currentEntryId = nil
        mirror = []
        unmirroredTracks = [:]
        injectedNext = nil
        currentTime = 0
        isPlaying = false
        pendingStart = .none
    }

    func seekTo(time: Double) {
        // Clamp seek position to the engine's actual duration to prevent seek
        // errors when the DB-stored duration differs from the actual track
        // duration, this happens in edge-cases for MP3, although it is fixed
        // in MetadataEngine so hard refresh on library should resolve this.
        let engineDuration = audioPlayer.duration
        let clampedTime = engineDuration > 0 ? min(time, engineDuration) : time
        audioPlayer.seek(to: clampedTime)
        currentTime = clampedTime
        restoredPosition = clampedTime

        NotificationCenter.default.post(
            name: NSNotification.Name("PlayerDidSeek"),
            object: nil,
            userInfo: ["time": time]
        )

        // The engine re-anchors the Now Playing tile on its own seek.
    }

    func setVolume(_ newVolume: Float) {
        volume = max(0, min(1, newVolume))
    }

    /// Wires the system remote command center (lock screen / Control Center) to
    /// this manager, so the transport buttons drive Petrichor's own queue.
    func connectRemoteCommandCenter() {
        remoteCommandManager.connectRemoteCommandCenter(
            audioPlayer: self,
            playlistManager: playlistManager
        )
    }

    func startPlayback(of fullTrack: FullTrack, lightweightTrack: Track) {
        // Hand the restore/watchdog position over explicitly (see startQueue's resumeAt).
        let resumeAt = restoredPosition
        restoredPosition = 0

        // A track that is in the queue starts as a queue entry, so the engine can
        // advance through the rest of the queue by itself.
        let queue = playlistManager.currentQueue
        let cursor = playlistManager.currentQueueIndex
        let cursorNamesTrack = queue.indices.contains(cursor) && queue[cursor].url == lightweightTrack.url
        if let position = cursorNamesTrack ? cursor : queue.firstIndex(where: { $0.url == lightweightTrack.url }) {
            startQueue(at: position, resumeAt: resumeAt)
        } else {
            startOffQueueTrack(lightweightTrack, url: fullTrack.url, resumeAt: resumeAt)
        }
        // adoptCurrentEntry kicks off an async fetch; we already have the record.
        currentFullTrack = fullTrack
    }
}
