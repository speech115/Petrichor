//
// PlaybackManager class extension
//
// Queue-mirroring mutations called by `PlaylistManager` and engine skip handling.
//

import Foundation

extension PlaybackManager {
    // MARK: - Queue mirroring (called by PlaylistManager)

    /// Installs the current queue in the engine and starts `index`.
    ///
    /// `resumeAt` is passed explicitly rather than read from `restoredPosition`: that
    /// field is also set by every seek, so picking it up here would resume a freshly
    /// chosen track at the position of the one before it.
    func startQueue(at index: Int, resumeAt: Double = 0) {
        cancelDeferredQueueStart()

        let tracks = playlistManager.currentQueue
        guard tracks.indices.contains(index) else { return }

        if libraryManager.isFolderAccessResolutionPending,
           !FileManager.default.fileExists(atPath: tracks[index].url.path) {
            deferStartQueueUntilFolderAccessResolved(
                expectedSortedIDs: tracks.map(\.id).sorted(),
                targetTrackID: tracks[index].id,
                fallbackIndex: index,
                resumeAt: resumeAt
            )
            return
        }

        startQueueAfterAccessResolution(at: index, resumeAt: resumeAt)
    }

    internal func cancelDeferredQueueStart() {
        deferredStartEpoch &+= 1
        deferredStartTask?.cancel()
        deferredStartTask = nil
    }

    private func deferStartQueueUntilFolderAccessResolved(
        expectedSortedIDs: [String],
        targetTrackID: String,
        fallbackIndex: Int,
        resumeAt: Double
    ) {
        // Queue B replaces any active/mirrored queue (Queue A). Clear Queue A's mirror & engine
        // session immediately so Pause, jump, or shuffle during deferral never act on Queue A.
        audioPlayer.stop()
        currentTrack = nil
        currentFullTrack = nil
        currentEntryId = nil
        pendingStart = .none
        isPlaying = false
        rebuildQueueMirror(for: [])
        audioPlayer.clearQueue()

        let expectedEpoch = deferredStartEpoch
        deferredStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await libraryManager.awaitFolderAccessResolution()
            guard !Task.isCancelled, self.deferredStartEpoch == expectedEpoch else { return }
            self.deferredStartTask = nil
            self.playlistManager.reconcileRelocatedTracks()
            let currentQueue = self.playlistManager.currentQueue
            guard currentQueue.map(\.id).sorted() == expectedSortedIDs else { return }
            let startIndex = currentQueue.firstIndex { $0.id == targetTrackID } ?? fallbackIndex
            self.startQueueAfterAccessResolution(at: startIndex, resumeAt: resumeAt)
        }
    }

    private func startQueueAfterAccessResolution(at index: Int, resumeAt: Double) {
        let tracks = playlistManager.currentQueue
        guard tracks.indices.contains(index) else { return }

        guard let startIndex = firstPlayableIndex(in: tracks, from: index) else { return }
        // Always, not only when the start moved: a caller that found the track
        // by URL (Play on a restored track) may hold a stale cursor, and the
        // cursor must name the entry that plays (I-2.2, D-1).
        playlistManager.advanceQueueIndex(to: startIndex)
        let track = tracks[startIndex]

        rebuildQueueMirror(for: tracks)
        adoptCurrentEntry(mirror[startIndex].entryId, track: track, at: resumeAt)
        beginEngineSession(
            mirrorEntries(), startingAt: startIndex, entryId: mirror[startIndex].entryId, resumeAt: resumeAt
        )
        Logger.info("Started queue at: \(track.title)")
    }

    /// The first entry from `index` onward whose file is still on disk, searched in
    /// the order the current repeat mode would play them. Each entry is tested at
    /// most once: recursing through `playNextTrack` would spin forever on repeat-one
    /// and cycle forever on repeat-all.
    private func firstPlayableIndex(in tracks: [Track], from index: Int) -> Int? {
        let candidates = candidateIndices(count: tracks.count, from: index)

        for candidate in candidates {
            if FileManager.default.fileExists(atPath: tracks[candidate].url.path) {
                return candidate
            }
            Logger.warning("Track file does not exist: \(tracks[candidate].url.path)")
            if candidate == index {
                NotificationManager.shared.addMessage(
                    .error, String(localized: "Cannot play '\(tracks[candidate].title)': File not found")
                )
            }
        }

        if candidates.count > 1 {
            NotificationManager.shared.addMessage(
                .error, String(localized: "No playable tracks left in the queue")
            )
        }
        return nil
    }

    // Repeat-one never moves off the chosen entry, so there is nothing to fall
    // back to; repeat-all wraps to the front, repeat-off stops at the end.
    private func candidateIndices(count: Int, from index: Int) -> [Int] {
        switch playlistManager.repeatMode {
        case .one:
            return [index]
        case .all:
            return (0..<count).map { (index + $0) % count }
        case .off:
            return Array(index..<count)
        }
    }

    /// Installs a one-entry queue for a track that isn't in `currentQueue` (a restored
    /// track before any queue exists).
    func startOffQueueTrack(_ track: Track, url: URL, resumeAt: Double) {
        cancelDeferredQueueStart()

        let entryId = AudioEntryId.fresh()
        mirror = []
        unmirroredTracks = [entryId.id: track]
        injectedNext = nil

        adoptCurrentEntry(entryId, track: track, at: resumeAt)
        beginEngineSession(
            [QueueEntry(entryId: entryId, url: url)], startingAt: 0, entryId: entryId, resumeAt: resumeAt
        )
        Logger.info("Started playback: \(track.title)")
    }

    /// Hands the engine a queue and starts it, deferring a restore resume to the
    /// `.paused` transition the paused load produces so it can't race the async open.
    private func beginEngineSession(
        _ entries: [QueueEntry], startingAt index: Int, entryId: AudioEntryId, resumeAt: Double
    ) {
        pendingStart = resumeAt > 0 ? .resumeWhenPaused(entryId, at: resumeAt) : .none
        // Replacing a *paused* session in place hands the incoming track the outgoing
        // one's transport position; while playing, in-place keeps the switch seamless.
        if resumeAt == 0, audioPlayer.state == .paused {
            audioPlayer.stop()
        }
        audioPlayer.setQueue(entries, startingAt: index, startPaused: resumeAt > 0)
    }

    /// Jumps to a queue position, leaving the rest of the queue in place.
    func jumpToQueueEntry(at index: Int) {
        let hadPendingDeferredStart = deferredStartTask != nil
        cancelDeferredQueueStart()
        guard !hadPendingDeferredStart, let engineIndex = engineIndex(ofQueuePosition: index) else {
            // Not mirrored (or deferred start hadn't rebuilt `mirror` yet) - rebuild from the queue.
            startQueue(at: index)
            return
        }

        clearInjectedNext()
        pendingStart = .none
        adoptCurrentEntry(mirror[index].entryId, track: playlistManager.currentQueue[index])
        audioPlayer.playQueueEntry(at: engineIndex)
        Logger.info("Jumped to queue entry: \(playlistManager.currentQueue[index].title)")
    }

    func queueDidInsert(_ track: Track, at index: Int) {
        guard !mirror.isEmpty else { return }
        let entryId = AudioEntryId.fresh()
        let clamped = min(max(index, 0), mirror.count)
        mirror.insert(MirroredEntry(entryId: entryId, track: track), at: clamped)

        let entry = QueueEntry(entryId: entryId, url: track.url)
        // Resolve the destination through the entry that follows it, so an injected
        // lookahead between them doesn't skew the index.
        if let engineIndex = engineIndex(ofQueuePosition: clamped + 1) {
            audioPlayer.insert(entry, at: engineIndex)
        } else {
            audioPlayer.append(entry)
        }
        primeRepeatLookahead()
    }

    func queueDidAppend(_ track: Track) {
        queueDidInsert(track, at: mirror.count)
    }

    func queueDidRemove(at index: Int) {
        guard mirror.indices.contains(index) else { return }
        // Removing the engine's current entry would make it advance or stop; the
        // callers guard against it, so refuse rather than disturb playback.
        guard mirror[index].entryId != currentEntryId else { return }
        let entryId = mirror.remove(at: index).entryId
        audioPlayer.removeQueueEntry(id: entryId)
        primeRepeatLookahead()
    }

    func queueDidMove(from source: Int, to destination: Int) {
        guard mirror.indices.contains(source), mirror.indices.contains(destination) else { return }
        let entry = mirror[source]
        // Read both engine indices before mutating: afterwards the destination slot
        // holds the entry being moved.
        let from = audioPlayer.queueIndex(of: entry.entryId)
        let to = engineIndex(ofQueuePosition: destination)

        mirror.remove(at: source)
        mirror.insert(entry, at: destination)

        if let from, let to {
            audioPlayer.move(from: from, to: engineMoveDestination(from: from, to: to))
        }
        primeRepeatLookahead()
    }

    /// Drops an entry the engine discarded as undecodable. Keyed by identity and
    /// applied to the mirror and the app queue together: routing it through the
    /// index-based removal path lets either side refuse and leaves the two queues
    /// differing in membership, which every later edit assumes cannot happen.
    func dropSkippedEntry(_ entryId: AudioEntryId) {
        unmirroredTracks.removeValue(forKey: entryId.id)
        if injectedNext?.entryId == entryId {
            injectedNext = nil
        }
        guard let position = queuePosition(ofEntry: entryId) else { return }
        mirror.remove(at: position)
        playlistManager.dropQueueEntry(at: position)
    }

    func queueDidClear() {
        mirror = []
        unmirroredTracks = [:]
        injectedNext = nil
        audioPlayer.clearQueue()
    }

    /// Shuffles the upcoming entries engine-side and mirrors the resulting order back
    /// into the app queue. Engine-led because it is the only reordering that must not
    /// restart the playing track. Returns nil when there is no usable mirror, leaving
    /// the caller to shuffle app-side rather than silently doing nothing.
    func shuffleUpcomingQueueEntries() -> [Track]? {
        guard !mirror.isEmpty else { return nil }

        clearInjectedNext()

        // Verify membership BEFORE shuffling: bailing afterwards would leave the
        // engine reordered while the mirror and app queue kept their old order.
        let byId = Dictionary(uniqueKeysWithValues: mirror.map { ($0.entryId, $0) })
        guard Set(audioPlayer.queue) == Set(byId.keys) else {
            Logger.error("Engine queue diverged from the mirror; skipping shuffle")
            return nil
        }

        audioPlayer.shuffleQueue()
        let reordered = audioPlayer.queue.compactMap { byId[$0] }
        guard reordered.count == mirror.count else {
            Logger.error("Shuffle read-back dropped entries; leaving the queue order untouched")
            return nil
        }

        mirror = reordered
        return reordered.map(\.track)
    }
}
