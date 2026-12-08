//
//  AVQueuePlayerQueue.swift
//  Petrichor
//
//  Queue mutations and lookahead player-item windowing for AVQueuePlayerBackend.
//

import AVFoundation
import Foundation

extension AVQueuePlayerBackend {
    var queue: [AudioEntryId] { entries.map(\.entryId) }

    func queueIndex(of entryId: AudioEntryId) -> Int? {
        entries.firstIndex { $0.entryId == entryId }
    }

    var hasQueuedSuccessor: Bool { currentIndex + 1 < entries.count }

    func setQueue(_ newEntries: [QueueEntry], startingAt index: Int, startPaused: Bool = false) {
        entries = newEntries
        currentIndex = newEntries.isEmpty ? 0 : max(0, min(index, newEntries.count - 1))
        rebuildPlayerItems(startPaused: startPaused)
    }

    func insert(_ entry: QueueEntry, at index: Int) {
        let position = max(0, min(index, entries.count))
        entries.insert(entry, at: position)
        if position <= currentIndex { currentIndex += 1 }
        refillUpcomingItems()
    }

    func append(_ entry: QueueEntry) {
        entries.append(entry)
        refillUpcomingItems()
    }

    func insertNext(_ entry: QueueEntry) {
        insert(entry, at: currentIndex + 1)
    }

    func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source) else { return }
        let entry = entries.remove(at: source)
        // The shared engine contract uses the destination before removal.
        let target = max(0, min(destination > source ? destination - 1 : destination, entries.count))
        entries.insert(entry, at: target)

        if source == currentIndex {
            currentIndex = target
        } else if source < currentIndex, target >= currentIndex {
            currentIndex -= 1
        } else if source > currentIndex, target <= currentIndex {
            currentIndex += 1
        }
        refillUpcomingItems()
    }

    func removeQueueEntry(at index: Int) {
        guard entries.indices.contains(index) else { return }
        let removesLoadedEntry = index == currentIndex && player.currentItem != nil
        entries.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        } else if index == currentIndex {
            currentIndex = min(currentIndex, max(0, entries.count - 1))
        }
        if removesLoadedEntry, index < entries.count {
            // Its item must leave the player too: left in place it plays as an
            // orphan no entry names, and its end stops the queue (I-1.3, D-6).
            rebuildPlayerItems(startPaused: !wantsPlayback)
        } else if removesLoadedEntry {
            wantsPlayback = false
            player.removeAllItems()
            clearItemTracking()
        } else {
            refillUpcomingItems()
        }
        notifyStateIfChanged()
    }

    func removeQueueEntry(id: AudioEntryId) {
        guard let index = queueIndex(of: id) else { return }
        removeQueueEntry(at: index)
    }

    func clearQueue() {
        entries.removeAll()
        currentIndex = 0
        wantsPlayback = false
        player.removeAllItems()
        clearItemTracking()
        notifyStateIfChanged()
    }

    func playQueueEntry(at index: Int, startPaused: Bool = false) {
        guard entries.indices.contains(index) else { return }
        currentIndex = index
        rebuildPlayerItems(startPaused: startPaused)
    }

    func shuffleQueue() {
        guard currentIndex + 1 < entries.count else { return }
        let head = entries[...currentIndex]
        let tail = entries[(currentIndex + 1)...].shuffled()
        entries = Array(head) + tail
        refillUpcomingItems()
    }

    // MARK: - Player items

    /// Ставит текущий трек и до `lookaheadItemCount` следующих: преемник уже
    /// загружен в плеер, поэтому переход происходит без паузы.
    func rebuildPlayerItems(startPaused: Bool) {
        player.removeAllItems()
        clearItemTracking()

        guard !entries.isEmpty else {
            notifyStateIfChanged()
            return
        }

        let end = min(entries.count, currentIndex + 1 + Self.lookaheadItemCount)
        for entry in entries[currentIndex..<end] {
            player.insert(makePlayerItem(for: entry), after: nil)
        }
        if startPaused {
            wantsPlayback = false
            player.pause()
        } else {
            startPlayer()
        }
        notifyStateIfChanged()
    }

    /// Пересобирает только ещё не прозвучавший хвост (до `lookaheadItemCount`
    /// треков), не трогая играющий трек.
    func refillUpcomingItems() {
        guard !entries.isEmpty else {
            player.removeAllItems()
            clearItemTracking()
            return
        }
        guard player.currentItem != nil else { return }

        let end = min(entries.count, currentIndex + 1 + Self.lookaheadItemCount)
        let upcoming = entries[(currentIndex + 1)..<end]
        let preloaded = player.items().dropFirst()
        // Edits beyond the lookahead window must not reopen its files or
        // discard the next track's already prepared decoder.
        guard preloaded.map({ itemEntryMap[ObjectIdentifier($0)] }) != upcoming.map({ Optional($0.entryId) }) else {
            return
        }
        for item in preloaded {
            player.remove(item)
            removeTracking(for: item)
        }
        for entry in upcoming {
            player.insert(makePlayerItem(for: entry), after: nil)
        }
    }

    /// Продолжает очередь с преемника failed *текущего* item, который встал
    /// на `currentIndex`. После удаления текущего item плеер стоит, даже если
    /// преемник был предзагружен, поэтому играть он начинает только по
    /// `wantsPlayback`: сбой на паузе звук не включает.
    func continuePastFailedCurrentItem() {
        if player.currentItem == nil, entries.indices.contains(currentIndex) {
            player.insert(makePlayerItem(for: entries[currentIndex]), after: nil)
        }
        if wantsPlayback {
            player.play()
        }
    }

    /// Builds a fresh `AVPlayerItem` for `entry` and starts tracking it so a
    /// later load/playback failure can be attributed back to `entry.entryId`.
    func makePlayerItem(for entry: QueueEntry) -> AVPlayerItem {
        let item = AVPlayerItem(url: entry.url)
        let key = ObjectIdentifier(item)
        itemEntryMap[key] = entry.entryId
        itemObjectMap[key] = item
        itemStatusObservations[key] = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            // Never mutate the tracking dictionaries re-entrantly from inside
            // their KVO registration/removal.
            self?.enqueueAVFoundationEvent(.itemFailed(key, error: nil))
        }
        return item
    }

    /// Stops tracking `item` - called once it has left the player.
    func removeTracking(for item: AVPlayerItem) {
        let key = ObjectIdentifier(item)
        itemStatusObservations.removeValue(forKey: key)?.invalidate()
        itemEntryMap.removeValue(forKey: key)
        itemObjectMap.removeValue(forKey: key)
        failedItemKeys.remove(key)
    }

    func clearItemTracking() {
        itemStatusObservations.values.forEach { $0.invalidate() }
        itemStatusObservations.removeAll()
        itemEntryMap.removeAll()
        itemObjectMap.removeAll()
        failedItemKeys.removeAll()
    }
}
