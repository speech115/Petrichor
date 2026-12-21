//
// PlaybackManager class extension
//
// This extension owns the engine queue mirror: Petrichor's queue lives in
// `PlaylistManager`, and this keeps the engine's copy of it in step so the engine
// can advance through the queue by itself. Positions are joined by entry id
// (`mirror`), never by assuming both arrays are index-aligned.
//

import Combine
import Foundation

extension PlaybackManager {
    /// Re-primes the repeat lookahead when the mode changes mid-track. Queue edits
    /// don't need it: they mutate the engine queue, which re-primes its own pre-decode.
    func observeRepeatModeForLookahead() {
        playlistManager.$repeatMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.currentTrack != nil else { return }
                let state = self.audioPlayer.state
                guard state == .playing || state == .paused else { return }
                self.primeRepeatLookahead()
            }
            .store(in: &queueObservers)
    }

    // MARK: - Mirror lookups

    /// Rebuilds the mirror with a fresh entry per track.
    func rebuildQueueMirror(for tracks: [Track]) {
        mirror = tracks.map { MirroredEntry(entryId: .fresh(), track: $0) }
        unmirroredTracks = [:]
        injectedNext = nil
    }

    func mirrorEntries() -> [QueueEntry] {
        mirror.map { QueueEntry(entryId: $0.entryId, url: $0.track.url) }
    }

    /// The track an entry plays, whether it is a queue member or a lookahead.
    func track(forEntry entryId: AudioEntryId) -> Track? {
        mirror.first { $0.entryId == entryId }?.track ?? unmirroredTracks[entryId.id]
    }

    /// The `currentQueue` position an entry maps to, or nil if it isn't mirrored.
    func queuePosition(ofEntry entryId: AudioEntryId) -> Int? {
        mirror.firstIndex { $0.entryId == entryId }
    }

    /// The engine index holding the entry mirrored at `position`, or nil if the
    /// engine has dropped it (an unplayable entry it removed itself).
    func engineIndex(ofQueuePosition position: Int) -> Int? {
        guard mirror.indices.contains(position) else { return nil }
        return audioPlayer.queueIndex(of: mirror[position].entryId)
    }

    /// Whether a queue is currently mirrored into the engine.
    var hasMirroredQueue: Bool {
        !mirror.isEmpty
    }

    func updateMirroredTracks(using tracksById: [Int64: Track]) {
        for index in mirror.indices {
            let entry = mirror[index]
            guard let updated = relocatedTrackCopy(from: entry.track, tracksById: tracksById) else { continue }
            mirror[index] = MirroredEntry(entryId: entry.entryId, track: updated)
            if updated.url != entry.track.url, entry.entryId != currentEntryId {
                replaceEngineQueueEntry(entryId: entry.entryId, url: updated.url)
            }
        }
        updateUnmirroredTracks(using: tracksById)
        updateInjectedNextTrack(using: tracksById)
    }

    private func updateUnmirroredTracks(using tracksById: [Int64: Track]) {
        for (key, existing) in unmirroredTracks {
            if let updated = relocatedTrackCopy(from: existing, tracksById: tracksById) {
                unmirroredTracks[key] = updated
            }
        }
    }

    private func updateInjectedNextTrack(using tracksById: [Int64: Track]) {
        guard let injected = injectedNext,
              let updated = relocatedTrackCopy(from: injected.track, tracksById: tracksById) else { return }
        injectedNext = InjectedNext(entryId: injected.entryId, track: updated, standsInFor: injected.standsInFor)
        if updated.url != injected.track.url {
            replaceEngineQueueEntry(entryId: injected.entryId, url: updated.url)
        }
    }

    private func relocatedTrackCopy(from existing: Track, tracksById: [Int64: Track]) -> Track? {
        guard let trackId = existing.trackId, var updated = tracksById[trackId] else { return nil }
        updated.albumArtworkData = existing.albumArtworkData
        updated.albumArtworkThumbnail = existing.albumArtworkThumbnail
        return updated
    }

    private func replaceEngineQueueEntry(entryId: AudioEntryId, url: URL) {
        guard let engineIdx = audioPlayer.queueIndex(of: entryId) else { return }
        audioPlayer.removeQueueEntry(at: engineIdx)
        audioPlayer.insert(QueueEntry(entryId: entryId, url: url), at: engineIdx)
    }

    /// The queue position now playing, for a caller resyncing its cursor.
    var mirroredQueuePosition: Int? {
        currentEntryId.flatMap { queuePosition(ofEntry: $0) }
    }

    // MARK: - Repeat lookahead

    /// Injects the successor when repeat makes it differ from the queue's natural
    /// order: repeat-one always, repeat-all at the last entry. In every other case
    /// the queue order is already right and the engine primes it unaided.
    func primeRepeatLookahead() {
        guard !mirror.isEmpty, let next = playlistManager.peekNextTrack() else {
            clearInjectedNext()
            return
        }

        guard next.index != playlistManager.currentQueueIndex + 1 else {
            // The engine's own successor is the right one.
            clearInjectedNext()
            return
        }

        if let injected = injectedNext, injected.standsInFor == next.index {
            return
        }

        clearInjectedNext()
        let entryId = AudioEntryId.fresh()
        injectedNext = InjectedNext(entryId: entryId, track: next.track, standsInFor: next.index)
        unmirroredTracks[entryId.id] = next.track
        audioPlayer.insertNext(QueueEntry(entryId: entryId, url: next.track.url))
        Logger.info("Primed repeat lookahead: \(next.track.title)")
    }

    func clearInjectedNext() {
        guard let injected = injectedNext else { return }
        audioPlayer.removeQueueEntry(id: injected.entryId)
        unmirroredTracks.removeValue(forKey: injected.entryId.id)
        injectedNext = nil
    }

    /// Folds a just-started injected entry into the mirror: it replaces the entry
    /// mirrored at `standsInFor` and moves into that slot. Both engine calls happen
    /// after the audio transition, so the boundary stays gapless.
    func absorbInjectedEntry(_ injected: InjectedNext) {
        injectedNext = nil
        unmirroredTracks.removeValue(forKey: injected.entryId.id)

        let position = injected.standsInFor
        guard mirror.indices.contains(position) else { return }

        if let displacedIndex = audioPlayer.queueIndex(of: mirror[position].entryId) {
            audioPlayer.removeQueueEntry(at: displacedIndex)
        }
        mirror[position] = MirroredEntry(entryId: injected.entryId, track: injected.track)

        // Slide it into the slot it now represents, so the engine's order still
        // matches the queue and its next pre-decode is the right track.
        if let from = audioPlayer.queueIndex(of: injected.entryId), from != position {
            audioPlayer.move(from: from, to: engineMoveDestination(from: from, to: position))
        }
    }

    /// Translates an app destination index into the pre-removal index the engine's
    /// `move` expects: it removes first, then inserts at `to - 1` for a forward move.
    func engineMoveDestination(from: Int, to: Int) -> Int {
        to > from ? to + 1 : to
    }

    // MARK: - Following the engine

    /// Syncs app state to an engine-driven advance - the engine moved to the next
    /// entry on its own. The audio is already playing.
    func handleEngineAdvance(to entryId: AudioEntryId, track: Track) {
        currentTrack = track
        currentFullTrack = nil
        currentEntryId = entryId
        currentTime = 0
        // The engine's word, not an assumption: an advance can land paused
        // (a pause on the track boundary, D-7).
        isPlaying = audioPlayer.state == .playing

        if let position = queuePosition(ofEntry: entryId) {
            playlistManager.advanceQueueIndex(to: position)
        }

        publishNowPlayingMetadata(for: track)
        loadFullTrack(for: track)
        primeRepeatLookahead()
        Logger.info("Advanced to: \(track.title)")
    }

    /// Fetches the full record for pause/resume and the detail UI, discarding the
    /// result if the track changed while it was in flight.
    func loadFullTrack(for track: Track) {
        Task { [weak self] in
            guard let self else { return }
            let full = try? await track.fullTrack(using: self.libraryManager.databaseManager.dbQueue)
            await MainActor.run {
                if self.currentTrack?.url == track.url { self.currentFullTrack = full }
            }
        }
    }

    /// Seats `track` as the playback subject and fires the per-track side effects.
    /// The single definition of what it means for a track to become current.
    func adoptCurrentEntry(_ entryId: AudioEntryId, track: Track, at position: Double = 0) {
        pendingStart = .none
        restoredPosition = 0
        currentTrack = track
        currentFullTrack = nil
        currentEntryId = entryId
        currentTime = position
        loadFullTrack(for: track)
        // The cover does not wait for the audio to open: the engine's start
        // callback can come a second later.
        enrichCurrentTrackArtwork(track, publishingMetadata: false)
    }
}
