//
// PlaylistManager class extension
//
// This extension contains methods managing playback queue.
//

import Foundation

extension PlaylistManager {
    func createLibraryQueue() {
        guard let library = libraryManager else { return }
        replaceCurrentQueue(library.tracks)
        currentPlaylist = nil
        queueSourceName = nil
        currentQueueSource = .library
        Logger.info("Created playback queue from library")
        if isShuffleEnabled {
            shuffleCurrentQueue()
            Logger.info("Shuffled the playback queue")
        }
    }

    func clearQueue() {
        currentQueue.removeAll()
        currentQueueIndex = -1
        currentPlaylist = nil
        queueSourceName = nil
        audioPlayer?.stop()
        audioPlayer?.queueDidClear()
        audioPlayer?.currentTrack = nil
        Logger.info("Cleared playback queue")
    }

    func playNext(_ track: Track) {
        if currentQueue.isEmpty || currentQueueIndex < 0 {
            replaceCurrentQueue([track], index: 0)
            audioPlayer?.startQueue(at: 0)
            return
        }

        if let existingIndex = currentQueue.firstIndex(where: { $0.id == track.id }) {
            // The playing track is already "next" in the only sense that matters, and
            // removing the engine's current entry would make it advance or stop.
            guard existingIndex != currentQueueIndex else { return }

            currentQueue.remove(at: existingIndex)
            if existingIndex <= currentQueueIndex {
                currentQueueIndex -= 1
            }
            // After the cursor: the mirror re-primes the repeat lookahead from it,
            // and a stale cursor indexes past the end of the shortened queue.
            audioPlayer?.queueDidRemove(at: existingIndex)
        }

        // Read after the dedupe removal, which can shift the cursor down by one.
        let position = min(currentQueueIndex + 1, currentQueue.count)
        let lightTrack = track.withoutArtwork()
        currentQueue.insert(lightTrack, at: position)
        audioPlayer?.queueDidInsert(lightTrack, at: position)
        Logger.info("Added track to playback queue to play up next")
    }

    func addToQueue(_ track: Track) {
        if currentQueue.isEmpty {
            replaceCurrentQueue([track], index: 0)
            audioPlayer?.startQueue(at: 0)
            return
        }

        if !currentQueue.contains(where: { $0.id == track.id }) {
            let lightTrack = track.withoutArtwork()
            currentQueue.append(lightTrack)
            audioPlayer?.queueDidAppend(lightTrack)
            Logger.info("Added track to playback queue")
        }
    }

    /// Puts several tracks after the current one (`playNext`) or at the end,
    /// keeping their order.
    func enqueue(_ tracks: [Track], playNext: Bool) {
        guard let first = tracks.first else { return }

        // With an empty queue there is no current track to insert relative to, and
        // the single-track ops would start playback on the wrong track (the reversed
        // play-next loop would leave the last track playing). Start the whole set in
        // natural order instead.
        guard !currentQueue.isEmpty else {
            playTrack(first, fromTracks: tracks)
            return
        }

        // Queue ops are single-track. For "play next", insert in reverse so the first
        // selected track ends up immediately after the current one; for the tail,
        // append in natural order.
        if playNext {
            for track in tracks.reversed() { self.playNext(track) }
        } else {
            for track in tracks { addToQueue(track) }
        }
    }

    func removeFromQueue(at index: Int) {
        guard index >= 0 && index < currentQueue.count else { return }

        if index == currentQueueIndex {
            return
        }

        currentQueue.remove(at: index)
        if index < currentQueueIndex {
            currentQueueIndex -= 1
        }
        // After the cursor: the mirror re-primes the repeat lookahead from it, and a
        // stale cursor indexes past the end of the shortened queue.
        audioPlayer?.queueDidRemove(at: index)
        Logger.info("Remove track from playback queue")
    }

    /// Drops a row the engine has already discarded, adjusting the cursor. The engine
    /// and mirror are updated by the caller, so this does not notify them back.
    func dropQueueEntry(at index: Int) {
        guard index >= 0, index < currentQueue.count else { return }
        currentQueue.remove(at: index)
        if index < currentQueueIndex {
            currentQueueIndex -= 1
        } else if index == currentQueueIndex {
            currentQueueIndex = min(currentQueueIndex, currentQueue.count - 1)
        }
    }

    func moveInQueue(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex >= 0, sourceIndex < currentQueue.count,
              destinationIndex >= 0, destinationIndex < currentQueue.count,
              sourceIndex != destinationIndex else { return }

        let track = currentQueue.remove(at: sourceIndex)
        currentQueue.insert(track, at: destinationIndex)

        if sourceIndex == currentQueueIndex {
            currentQueueIndex = destinationIndex
        } else if sourceIndex < currentQueueIndex && destinationIndex >= currentQueueIndex {
            currentQueueIndex -= 1
        } else if sourceIndex > currentQueueIndex && destinationIndex <= currentQueueIndex {
            currentQueueIndex += 1
        }
        // After the cursor, so the mirror's repeat lookahead is primed from the
        // position the moved entry actually left behind.
        audioPlayer?.queueDidMove(from: sourceIndex, to: destinationIndex)
        Logger.info("Moved track in playback queue")
    }

    func playFromQueue(at index: Int) {
        guard index >= 0 && index < currentQueue.count else { return }

        currentQueueIndex = index
        audioPlayer?.jumpToQueueEntry(at: index)
    }

    /// Shuffles the upcoming entries, leaving played ones and the current track put.
    internal func shuffleCurrentQueue() {
        guard !currentQueue.isEmpty else { return }

        guard let audioPlayer, audioPlayer.hasMirroredQueue else {
            // No engine queue to disagree with. A restored track waiting for
            // Play stays current, with its predecessors, like the engine-side
            // shuffle keeps the playing one (I-2.2, D-1); with no current track
            // the whole queue is reordered.
            let currentId = audioPlayer?.currentTrack?.id
            if currentQueueIndex >= 0, let anchor = currentQueue.firstIndex(where: { $0.id == currentId }) {
                replaceCurrentQueue(
                    Array(currentQueue[...anchor]) + currentQueue[(anchor + 1)...].shuffled(),
                    index: anchor
                )
            } else {
                currentQueue.shuffle()
                currentQueueIndex = 0
            }
            Logger.info("Shuffled the playback queue")
            return
        }

        guard let reordered = audioPlayer.shuffleUpcomingQueueEntries() else { return }
        replaceCurrentQueue(reordered, index: audioPlayer.mirroredQueuePosition)
        // The shuffle dropped the repeat lookahead; it is primed from the new order.
        audioPlayer.primeRepeatLookahead()
        Logger.info("Shuffled the upcoming playback queue")
    }
}
