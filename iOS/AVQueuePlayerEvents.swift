//
//  AVQueuePlayerEvents.swift
//  Petrichor
//
//  KVO, AVFoundation notifications, failure handling, and media-reset recovery
//  for AVQueuePlayerBackend.
//

import AVFoundation
import Foundation
import os

enum AVFoundationEvent: Sendable {
    case currentItemChanged(ObjectIdentifier?)
    case durationChanged(ObjectIdentifier)
    case itemEnded(ObjectIdentifier)
    case itemFailed(ObjectIdentifier, error: NSError?)
    case timeControlChanged
    case seekCompleted
}

extension AVQueuePlayerBackend {
    // MARK: - KVO & Notifications

    func observeTrackChanges() {
        currentItemObservation = player.observe(\.currentItem, options: [.old, .new]) { [weak self] _, change in
            let key = change.newValue.flatMap(\.self).map(ObjectIdentifier.init)
            self?.enqueueAVFoundationEvent(.currentItemChanged(key))
        }
    }

    func handleCurrentItemChange(key: ObjectIdentifier?) {
        guard key == player.currentItem.map(ObjectIdentifier.init) else { return }
        durationObservation?.invalidate()
        durationObservation = nil
        guard let key,
              let item = player.currentItem,
              let entryId = itemEntryMap[key],
              let index = queueIndex(of: entryId) else { return }
        // Duration can become available after the current-item and transport
        // events. Publish that change even while paused, without a timer.
        durationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] _, _ in
            self?.enqueueAVFoundationEvent(.durationChanged(key))
        }
        currentIndex = index
        let started = entries[index].entryId
        onEvent(.started(started))
    }

    /// Catches the natural end of a track. Posted only for an item that
    /// really played to its end, so `removeAllItems` never triggers it.
    func observeItemEndNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemPlayedToEnd(_:)),
            name: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil
        )
    }

    @objc
    nonisolated private func handleItemPlayedToEnd(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem else { return }
        enqueueAVFoundationEvent(.itemEnded(ObjectIdentifier(item)))
    }

    private func handleItemEnded(key: ObjectIdentifier) {
        guard let item = itemObjectMap[key],
              let finishedEntryId = itemEntryMap[key],
              let finishedIndex = queueIndex(of: finishedEntryId),
              player.currentItem === item else { return }
        onEvent(.finished(finishedEntryId, .eof))

        let nextIndex = finishedIndex + 1
        guard nextIndex < entries.count else {
            // The manager shows the last track paused at 0:00 and resumes it on Play.
            seek(to: 0)
            currentIndex = min(finishedIndex, max(0, entries.count - 1))
            wantsPlayback = false
            notifyStateIfChanged()
            return
        }

        currentIndex = nextIndex
        if player.items().count == 1 {
            player.insert(makePlayerItem(for: entries[nextIndex]), after: item)
        }
        removeTracking(for: item)
        player.advanceToNextItem()
        // Only if still wanted: a pause that landed while this end-of-item
        // event waited on main keeps the next track paused (I-1.5, D-7).
        if wantsPlayback {
            player.play()
        }
        refillUpcomingItems()
    }

    func observeStateChanges() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            self?.enqueueAVFoundationEvent(.timeControlChanged)
        }
    }

    /// AVFoundation callbacks arrive on arbitrary queues. Main-queue FIFO
    /// preserves order without a custom sequencer (Task hops do not).
    nonisolated func enqueueAVFoundationEvent(_ event: AVFoundationEvent) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.handleAVFoundationEvent(event)
            }
        }
    }

    private func handleAVFoundationEvent(_ event: AVFoundationEvent) {
        switch event {
        case .currentItemChanged(let key):
            handleCurrentItemChange(key: key)
        case .durationChanged(let key):
            handleDurationChanged(key: key)
        case .itemEnded(let key):
            handleItemEnded(key: key)
        case let .itemFailed(key, error):
            handleItemFailure(key: key, notificationError: error)
        case .timeControlChanged:
            notifyStateIfChanged()
            publishNowPlaying()
        case .seekCompleted:
            publishNowPlaying()
        }
    }

    private func handleDurationChanged(key: ObjectIdentifier) {
        guard key == player.currentItem.map(ObjectIdentifier.init) else { return }
        publishNowPlaying()
    }

    func notifyStateIfChanged() {
        let newState = mapState(player.timeControlStatus)
        guard newState != previousState else { return }
        let previous = previousState
        previousState = newState
        onEvent(.stateChanged(from: previous, to: newState))
    }

    func mapState(_ status: AVPlayer.TimeControlStatus) -> AudioPlayerState {
        switch status {
        case .playing, .waitingToPlayAtSpecifiedRate:
            return entries.isEmpty ? .stopped : .playing
        case .paused:
            return entries.isEmpty ? .stopped : .paused
        @unknown default:
            return entries.isEmpty ? .stopped : .paused
        }
    }

    // MARK: - Queue item failures

    func observeItemFailureNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFailedToPlayToEndTime(_:)),
            name: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil
        )
    }

    @objc
    nonisolated private func handleFailedToPlayToEndTime(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem else { return }
        let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
        enqueueAVFoundationEvent(.itemFailed(ObjectIdentifier(item), error: error))
    }

    private func handleItemFailure(key: ObjectIdentifier, notificationError: NSError?) {
        guard let item = itemObjectMap[key],
              !failedItemKeys.contains(key),
              let entryId = itemEntryMap[key] else { return }
        failedItemKeys.insert(key)

        let error = notificationError ?? item.error
        if (error as NSError?)?.code == AVError.mediaServicesWereReset.rawValue {
            // The file is fine; the reset notification rebuilds the queue.
            if positionBeforeReset == nil { positionBeforeReset = currentPlaybackProgress }
            return
        }

        onEvent(.failed(Self.mapPlaybackError(error)))
        dropFailedEntry(entryId: entryId, item: item)
    }

    private func dropFailedEntry(entryId: AudioEntryId, item: AVPlayerItem) {
        guard let index = queueIndex(of: entryId) else {
            removeTracking(for: item)
            return
        }

        let wasCurrent = index == currentIndex && player.currentItem === item
        entries.remove(at: index)
        let queueEnded = wasCurrent && index == entries.count
        if index < currentIndex {
            currentIndex -= 1
        }
        currentIndex = min(currentIndex, max(0, entries.count - 1))

        onEvent(.skipped(entryId))
        player.remove(item)
        removeTracking(for: item)
        if queueEnded {
            wantsPlayback = false
            player.pause()
        } else if wasCurrent {
            continuePastFailedCurrentItem()
        }
        notifyStateIfChanged()
    }

    /// A media services reset kills the player and every item in it.
    func recoverFromMediaServicesReset() {
        let position = positionBeforeReset ?? currentPlaybackProgress
        positionBeforeReset = nil
        Logger.warning("Rebuilding the player after a media services reset at \(position)s, playing: \(wantsPlayback)")
        let volume = player.volume
        player.removeAllItems()
        player = AVQueuePlayer()
        player.volume = volume
        configurePlayer()
        rebuildPlayerItems(startPaused: !wantsPlayback)
        seek(to: position)
    }

    /// Maps an AVFoundation load/playback failure to `AudioPlayerError`.
    nonisolated static func mapPlaybackError(_ error: Error?) -> AudioPlayerError {
        guard let error else {
            return .engineError(NSError(
                domain: "AVQueuePlayerBackend",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unknown playback failure"]
            ))
        }

        let nsError = error as NSError
        if isFileNotFoundError(nsError) { return .fileNotFound }
        if isUnsupportedFormatError(nsError) { return .invalidFormat }
        return .engineError(error)
    }

    nonisolated private static func isFileNotFoundError(_ error: NSError) -> Bool {
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
             (NSURLErrorDomain, NSURLErrorFileDoesNotExist):
            return true
        default:
            break
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isFileNotFoundError(underlying)
        }
        return false
    }

    nonisolated private static func isUnsupportedFormatError(_ error: NSError) -> Bool {
        if error.domain == AVFoundationErrorDomain {
            switch error.code {
            case AVError.Code.fileFormatNotRecognized.rawValue,
                 AVError.Code.fileFailedToParse.rawValue,
                 AVError.Code.failedToParse.rawValue,
                 AVError.Code.decodeFailed.rawValue,
                 AVError.Code.undecodableMediaData.rawValue:
                return true
            default:
                break
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isUnsupportedFormatError(underlying)
        }
        return false
    }
}
