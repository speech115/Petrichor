//
// AVQueuePlayerBackend
//
// iOS `PlaybackBackend` built on `AVQueuePlayer`. Gapless transitions between
// tracks are a property of the queue architecture itself, not a setting: the
// player always holds the current item plus everything queued after it, so
// advancing to the next item never re-opens a file mid-playback.
//
// The equalizer is not supported on iOS: every EQ method is a no-op.
//
// Concurrency: playback state and delegate delivery are `@MainActor` isolated.
// AVFoundation KVO/notification callbacks may arrive on any thread, so those
// entry points carry only a Sendable item identity across a main-queue
// FIFO hop before touching backend state.
//
// Background playback and the lock-screen tile are this backend's
// responsibility too, wired up in `startPlayer()` on the first real start of
// playback (not `init`, so tests that never play never touch the session):
//   - `AudioSessionController` configures the `.playback` audio session and
//     reacts to interruptions/route changes.
//   - `NowPlayingPublisher` publishes the descriptive `MPNowPlayingInfoCenter`
//     tile from `setNowPlayingMetadata(_:)`.
// The lock-screen/Control Center transport *buttons* are not this backend's
// responsibility: `Managers/RemoteCommandManager.swift` owns the single
// `MPRemoteCommandCenter` registration for the whole app (routed through
// `PlaybackManager`, which knows about the queue and playlists - this
// backend only knows its own queue). Registering targets here too would
// double-fire every button tap.
//

import AVFoundation
import Foundation
import MediaPlayer
import os

@MainActor
final class AVQueuePlayerBackend: NSObject, PlaybackBackend {
    static let lookaheadItemCount = 1

    var onEvent: (PlaybackEvent) -> Void = { _ in }
    /// Kept for the shared surface; iOS has no effects chain.
    var effects = AudioEffects()

    /// Replaced after a media services reset: the old instance fails every
    /// item it is given from then on.
    var player = AVQueuePlayer()
    /// Playhead captured when a reset first failed an item. The dead player
    /// reports 0 by the time the reset notification arrives.
    var positionBeforeReset: Double?
    var entries: [QueueEntry] = []
    var currentIndex: Int = 0
    var currentItemObservation: NSKeyValueObservation?
    var durationObservation: NSKeyValueObservation?
    var timeControlObservation: NSKeyValueObservation?
    var previousState: AudioPlayerState = .stopped
    /// The metadata on the published tile, so the backend can re-publish it
    /// on its own play/pause/seek events (the lock screen extrapolates elapsed
    /// time from the published rate+elapsed anchor, and a stale anchor drifts
    /// while paused).
    private var nowPlayingMetadata: NowPlayingMetadata?
    /// The last metadata handed to `setNowPlayingMetadata`. It differs from
    /// `nowPlayingMetadata` while its cover decodes.
    private var requestedNowPlayingMetadata: NowPlayingMetadata?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkTask: Task<Void, Never>?
    private var nowPlayingArtworkRevision = 0

    // MARK: - Queue item failure tracking

    /// Maps a live `AVPlayerItem`'s identity to the queue entry it was built
    /// from, so a failure reported against the item (which carries no entry
    /// id of its own) can be attributed back to an `AudioEntryId`.
    var itemEntryMap: [ObjectIdentifier: AudioEntryId] = [:]
    var itemObjectMap: [ObjectIdentifier: AVPlayerItem] = [:]
    var itemStatusObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// De-dupes a single item's failure being reported twice - `.status ==
    /// .failed` (KVO) and `failedToPlayToEndTimeNotification` can both fire
    /// for the same underlying failure.
    var failedItemKeys: Set<ObjectIdentifier> = []

    /// Whether the app last asked the player to play. The system pauses
    /// `AVPlayer` before an interruption notification arrives, so the live
    /// `timeControlStatus` cannot tell whether to resume when it ends.
    var wantsPlayback = false

    private lazy var audioSession = AudioSessionController(
        onPause: { [weak self] in self?.pause() },
        onResume: { [weak self] in self?.resume() },
        onMediaServicesReset: { [weak self] in self?.recoverFromMediaServicesReset() },
        wantsPlayback: { [weak self] in self?.wantsPlayback == true }
    )

    override init() {
        super.init()
        configurePlayer()
        observeItemFailureNotifications()
        observeItemEndNotifications()
    }

    func configurePlayer() {
        player.actionAtItemEnd = .pause
        observeTrackChanges()
        observeStateChanges()
    }

    /// Every start of playback the user asks for goes through here. When the
    /// system refuses the session (a phone call), the player stays paused
    /// instead of reporting a play that makes no sound.
    func startPlayer() {
        guard audioSession.activate() else {
            wantsPlayback = false
            return
        }
        wantsPlayback = true
        player.play()
    }

    deinit {
        nowPlayingArtworkTask?.cancel()
        currentItemObservation?.invalidate()
        durationObservation?.invalidate()
        timeControlObservation?.invalidate()
        itemStatusObservations.values.forEach { $0.invalidate() }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - State

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    var state: AudioPlayerState { mapState(player.timeControlStatus) }

    /// Seconds played, matching `PlaybackEngine.currentPlaybackProgress`'s
    /// contract ("Current playback progress in seconds") and the macOS backend.
    var currentPlaybackProgress: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    var duration: Double {
        let seconds = player.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }

    #if DEBUG
    /// Сколько `AVPlayerItem` физически стоит в плеере. Тестовый доступ к
    /// lookahead-окну: `player.items()` недоступен извне класса.
    var preloadedItemCount: Int { player.items().count }
    var preloadedItemIdentities: [ObjectIdentifier] { player.items().map(ObjectIdentifier.init) }
    /// The loaded item, so a test can post its end-of-item notification.
    var currentPlayerItem: AVPlayerItem? { player.currentItem }
    #endif

    // MARK: - Transport

    func pause() {
        wantsPlayback = false
        player.pause()
        notifyStateIfChanged()
        publishNowPlaying()
    }

    func resume() {
        if player.currentItem == nil, !entries.isEmpty {
            // The queue ended on a track that failed to open: the player is empty.
            rebuildPlayerItems(startPaused: false)
        } else {
            startPlayer()
        }
        notifyStateIfChanged()
        publishNowPlaying()
    }

    func stop() {
        player.pause()
        clearQueue()
    }

    @discardableResult
    func seek(to time: Double) -> Bool {
        guard time.isFinite, time >= 0, player.currentItem != nil else { return false }
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] _ in
            // Re-publish once the seek actually lands: publishing before the
            // completion would hand the lock screen the *old* elapsed time as
            // the anchor, and it would keep extrapolating from it.
            self?.enqueueAVFoundationEvent(.seekCompleted)
        }
        return true
    }

    // MARK: - Now Playing

    func setNowPlayingMetadata(_ metadata: NowPlayingMetadata?) {
        let previous = requestedNowPlayingMetadata
        requestedNowPlayingMetadata = metadata

        guard metadata?.artworkData != previous?.artworkData else {
            // Same cover: publish now, unless its decode is still in flight
            // and will publish this metadata when it lands.
            guard nowPlayingArtworkTask == nil else { return }
            nowPlayingMetadata = metadata
            publishNowPlaying()
            return
        }

        nowPlayingArtworkRevision += 1
        let revision = nowPlayingArtworkRevision
        nowPlayingArtworkTask?.cancel()
        nowPlayingArtworkTask = nil

        guard let artworkData = metadata?.artworkData else {
            nowPlayingMetadata = metadata
            nowPlayingArtwork = nil
            publishNowPlaying()
            return
        }

        // The current tile, cover included, stays up until the new cover is
        // decoded, and then title and cover change together.
        nowPlayingArtworkTask = Task { @MainActor [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) {
                NowPlayingPublisher.prepareArtwork(from: artworkData)
            }.value
            guard !Task.isCancelled else { return }
            guard let self, self.nowPlayingArtworkRevision == revision else { return }
            self.nowPlayingArtworkTask = nil
            self.nowPlayingMetadata = self.requestedNowPlayingMetadata
            self.nowPlayingArtwork = NowPlayingPublisher.artwork(from: prepared)
            self.publishNowPlaying()
        }
    }

    /// Publishes the last metadata with the current playhead and rate.
    func publishNowPlaying() {
        guard let metadata = nowPlayingMetadata else {
            nowPlayingArtwork = nil
            NowPlayingPublisher.publish(nil, artwork: nil, elapsed: 0, duration: 0, rate: 0)
            return
        }
        NowPlayingPublisher.publish(
            metadata,
            artwork: nowPlayingArtwork,
            elapsed: currentPlaybackProgress,
            duration: duration,
            rate: Double(player.rate)
        )
    }
}
