import Foundation

// MARK: - Progress-freeze watchdog

/// Flags when the sampled engine position stops advancing while the engine
/// still reports playing (see watchProgressForFreeze).
final class ProgressFreezeWatchdog {
    enum Recovery {
        case none
        case reload
    }

    private static let recoveryThreshold: TimeInterval = 3.0

    private var lastSampled: Double = -1
    private var frozenSince: TimeInterval?
    private var attemptedTrackURL: URL?
    private var attempts = 0

    /// Reloads once the position stays pinned past the threshold, then stands
    /// down until progress moves or the track changes.
    func check(sampled: Double, isPlaying: Bool, trackURL: URL?) -> Recovery {
        guard sampled == lastSampled, isPlaying else {
            lastSampled = sampled
            frozenSince = nil
            attemptedTrackURL = nil
            attempts = 0
            return .none
        }

        let now = Date().timeIntervalSinceReferenceDate
        guard let frozenSince else {
            self.frozenSince = now
            return .none
        }
        guard now - frozenSince >= Self.recoveryThreshold, let trackURL else { return .none }

        if trackURL != attemptedTrackURL {
            attemptedTrackURL = trackURL
            attempts = 0
        }
        attempts += 1
        // Restart the clock so a follow-up check also waits a full threshold.
        self.frozenSince = nil

        // One reload per stuck track, then stand down to avoid a restart loop.
        return attempts == 1 ? .reload : .none
    }
}

extension PlaybackManager {
    /// Crescendo can pin the reported position while audio keeps playing
    /// (CrescendoKit issues #4/#5). Reloading the track at the frozen position
    /// rebuilds the engine session and re-syncs audio + progress bar.
    func watchProgressForFreeze(_ sampled: Double) {
        switch progressFreezeWatchdog.check(
            sampled: sampled, isPlaying: isPlaying, trackURL: currentTrack?.url
        ) {
        case .none:
            return
        case .reload:
            guard let fullTrack = currentFullTrack, let track = currentTrack else { return }
            Logger.warning(
                "Playback progress pinned at \(sampled)s while engine reports playing; "
                    + "reloading '\(track.title)'"
            )
            restoredPosition = sampled
            startPlayback(of: fullTrack, lightweightTrack: track)
        }
    }

    // MARK: - Engine events

    func handle(_ event: PlaybackEvent) {
        switch event {
        case .started(let entryId): engineStarted(entryId)
        case let .stateChanged(previous, newState): engineStateChanged(to: newState, from: previous)
        case let .finished(entryId, reason): engineFinished(entryId, reason: reason)
        case .failed(let error):
            Logger.error("Audio player error: \(error.localizedDescription)")
            NotificationManager.shared.addMessage(.error, String(localized: "Playback error: \(error.localizedDescription)"))
        case .skipped(let entryId):
            // The engine drops an entry it cannot decode and primes the one after it,
            // so the boundary stays gapless. Drop it from the app queue too: leaving
            // the row would make the two queues differ in membership, which every
            // later edit and the shuffle read-back both assume cannot happen.
            dropSkippedEntry(entryId)
            Logger.warning("Engine skipped an undecodable queue entry: \(entryId.id)")
            primeRepeatLookahead()
        }
    }

    private func engineStarted(_ entryId: AudioEntryId) {
        if let injected = self.injectedNext, injected.entryId == entryId {
            // A repeat lookahead started; fold it into the mirror, then treat it
            // like any other engine-driven advance.
            self.absorbInjectedEntry(injected)
            self.handleEngineAdvance(to: entryId, track: injected.track)
        } else if entryId != self.currentEntryId, let track = self.track(forEntry: entryId) {
            // The engine walked to the next queue entry on its own.
            self.handleEngineAdvance(to: entryId, track: track)
        } else if let started = self.track(forEntry: entryId) {
            // A paused load (the player rebuilt after a media services reset)
            // also reports its item here.
            self.isPlaying = self.audioPlayer.state == .playing
            // Adopted now, so the tile's timeline is this track's. Resolved by
            // id so a superseded load can't publish the wrong track.
            self.publishNowPlayingMetadata(for: started)
        } else {
            self.isPlaying = true
            Logger.warning("Started an entry the mirror cannot name: \(entryId.id)")
        }
        if self.audioPlayer.state == .playing, let started = self.track(forEntry: entryId) {
            self.libraryManager.markHeardForDiscover(started)
        }
        self.currentTime = self.audioPlayer.currentPlaybackProgress
        self.syncProgressTimer()
        Logger.info("Track started playing: \(entryId.id)")
    }

    private func engineStateChanged(to newState: AudioPlayerState, from previous: AudioPlayerState) {
        self.syncTransportState(engineState: newState)
        self.syncProgressTimer()

        // Finish a deferred restore-resume: the startPaused load has now
        // settled in `.paused`, so the asset is open and the seek+resume is
        // safe. Guarded by entry identity so an unrelated pause never trips it.
        if newState == .paused,
           case let .resumeWhenPaused(entryId, position) = self.pendingStart,
           entryId == self.currentEntryId {
            self.pendingStart = .none
            // startPaused adopts without a start callback, so restored tiles
            // publish here.
            if let track = self.currentTrack {
                self.publishNowPlayingMetadata(for: track)
            }
            if self.audioPlayer.seek(to: position) {
                self.currentTime = position
                self.audioPlayer.resume()
                Logger.info("Resumed restored playback from \(position)s")
            } else if let engineIndex = self.audioPlayer.queueIndex(of: entryId) {
                Logger.warning("Restore seek failed, starting from beginning")
                self.currentTime = 0
                self.audioPlayer.playQueueEntry(at: engineIndex)
            }
        }

        // Re-derive the repeat lookahead once the engine is actually playing.
        // This fires for every start path - fresh play, restored resume (which
        // goes startPaused -> seek -> resume), and resume-from-pause.
        if newState == .playing {
            self.primeRepeatLookahead()
            if let track = self.currentTrack {
                self.libraryManager.markHeardForDiscover(track)
            }
        }

        Logger.info("Player state changed: \(previous) → \(newState)")
    }

    private func engineFinished(_ entryId: AudioEntryId, reason stopReason: AudioPlayerStopReason) {
        // Credit the track that actually finished, resolved by entry id: on a
        // gapless advance currentTrack may already be the next track.
        // Resolve before forgetting, and only forget entries the mirror does not
        // own - a queue member outlives its finish and can be played again.
        let finishedTrack = self.track(forEntry: entryId)
        self.unmirroredTracks.removeValue(forKey: entryId.id)

        guard self.currentTrack != nil else {
            Logger.info("Ignoring finish - no current track")
            return
        }

        Logger.info("Track finished (reason: \(stopReason))")

        if stopReason == .eof, let finishedTrack {
            self.playlistManager.incrementPlayCount(for: finishedTrack)
            Logger.info("Track completed naturally, updating play count and last played date")
        }

        // Only tear down current playback when the finished entry is still
        // current; a stale finish that raced ahead of a gapless advance must not
        // flip isPlaying false under the now-playing track (which freezes its bar).
        let finishedEntryIsCurrent = entryId == self.currentEntryId

        switch stopReason {
        case .eof:
            self.restoredPosition = 0
            // The engine walks to the next entry itself, so a finish only ends
            // playback when it has stopped and nothing is queued after the current
            // entry. A gapless advance keeps it .playing and delivers the finish
            // before the start, so the state check is what tells them apart.
            if self.audioPlayer.state != .playing, !self.engineHasSuccessor, finishedEntryIsCurrent {
                self.currentTime = 0
                self.isPlaying = false
            }

        case .userAction:
            self.currentTime = 0

        case .error:
            self.currentTime = 0
            self.isPlaying = false
            Logger.error("Playback finished with error")
            NotificationManager.shared.addMessage(.error, String(localized: "Playback error occurred"))
        }
    }

    /// Whether the engine still has an entry queued after the current one - either a
    /// natural successor or an injected repeat lookahead.
    private var engineHasSuccessor: Bool {
        injectedNext != nil || audioPlayer.hasQueuedSuccessor
    }
}
