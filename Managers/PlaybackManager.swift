//
// PlaybackManager class
//
// This class handles track playback coordination with PlaybackEngine,
// including database updates, state persistence, and integration with
// PlaylistManager and RemoteCommandManager.
//

import AVFoundation
import Combine
import Foundation

@MainActor
class PlaybackManager: NSObject, ObservableObject {
    let playbackProgressState = PlaybackProgressState()

    // MARK: - Published Properties

    @Published var currentTrack: Track? {
        didSet {
            rowObservation.update(track: currentTrack)
            var hold = nowPlayingArtwork
            hold.trackChanged(to: currentTrack?.id, artwork: currentTrack?.artworkData)
            if hold != nowPlayingArtwork { nowPlayingArtwork = hold }
        }
    }
    /// The cover the player surfaces draw. Unlike `currentTrack.artworkData`
    /// it keeps the previous cover while the next track's loads, so a track
    /// change never blanks the artwork to a placeholder.
    @Published var nowPlayingArtwork = NowPlayingArtworkHold()
    @Published var isPlaying: Bool = false {
        didSet {
            rowObservation.update(isPlaying: isPlaying)
            syncProgressTimer()
            NotificationCenter.default.post(
                name: NSNotification.Name("PlaybackStateChanged"), object: nil)
        }
    }
    var currentTime: Double {
        get { playbackProgressState.currentTime }
        set {
            guard playbackProgressState.currentTime != newValue else { return }
            playbackProgressState.currentTime = newValue
        }
    }
    @Published var volume: Float = 0.7 {
        didSet {
            audioPlayer.volume = volume
        }
    }
    let rowObservation = PlaybackRowObservation()
    lazy var availabilityObservation = PlaybackAvailabilityObservation(manager: self)
    lazy var presentationObservation = PlaybackPresentationObservation(manager: self)

    // MARK: - Internal & Private Properties

    let audioPlayer: PlaybackEngine
    var currentFullTrack: FullTrack?
    private var progressUpdateTimer: DispatchSourceTimer?
    private var progressTimerInterval: Double = 0
    /// Views requesting fine progress sampling (main-window and mini-player lyrics
    /// can be visible at once); sampling stays fine while any are.
    private var fineSamplingConsumers = 0
    var isProgressTimerActive: Bool { progressUpdateTimer != nil }
    // Detects a pinned engine position (see watchProgressForFreeze).
    let progressFreezeWatchdog = ProgressFreezeWatchdog()
    var restoredPosition: Double = 0

    /// A start the engine cannot take yet. The two cases never overlap: the latch
    /// is released by the adoption that queues the resume.
    enum PendingStart: Equatable {
        case none
        /// Play pressed before the restored track finished loading; honored by
        /// `prepareTrackForRestoration` once the track lands.
        case playWhenLoaded
        /// Seek and resume once this entry's paused load settles in `.paused`.
        /// Waiting for that transition instead of a fixed delay ensures the asset
        /// is open before the resume lands (the stuck-paused race on the async
        /// Crescendo backend); the entry identity keeps a user pause from tripping it.
        case resumeWhenPaused(AudioEntryId, at: Double)
    }

    var pendingStart = PendingStart.none {
        didSet { syncProgressTimer() }
    }

    /// Sound settings; every change reaches the engine and `UserDefaults`.
    var effects = AudioEffects() {
        didSet {
            audioPlayer.effects = effects
            effects.save(to: .standard)
        }
    }

    // MARK: - Engine queue mirror

    /// Identity of the track currently loaded in the engine.
    var currentEntryId: AudioEntryId?
    /// One element per `playlistManager.currentQueue` position, same order. Engine
    /// indices are looked up through these, never assumed equal, so an injected
    /// successor can't shift them. Empty while playing something outside the queue.
    var mirror: [MirroredEntry] = []
    /// Entries the mirror doesn't own but callbacks must still be able to name: the
    /// injected repeat lookahead, and the single entry used for an off-queue track.
    /// Kept separate so a finish can never punch a hole in queue order.
    var unmirroredTracks: [String: Track] = [:]
    /// A successor injected because repeat makes it differ from the queue's natural
    /// order. Not a queue member until it starts, at which point it takes over the
    /// position it stands in for (see `absorbInjectedEntry`).
    var injectedNext: InjectedNext?
    var queueObservers: Set<AnyCancellable> = []
    var artworkEnrichmentTask: Task<Void, Never>?
    var deferredStartTask: Task<Void, Never>?
    var deferredStartEpoch: UInt64 = 0
    struct MirroredEntry {
        let entryId: AudioEntryId
        let track: Track
    }

    struct InjectedNext {
        let entryId: AudioEntryId
        let track: Track
        /// The `currentQueue` position this entry occupies once it starts.
        let standsInFor: Int
    }

    // MARK: - Dependencies
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    // Transport commands only; the engine publishes the Now Playing info tile.
    let remoteCommandManager: RemoteCommandManager

    // MARK: - Initialization

    init(libraryManager: LibraryManager, playlistManager: PlaylistManager) {
        self.libraryManager = libraryManager
        self.playlistManager = playlistManager
        self.remoteCommandManager = RemoteCommandManager()
        self.audioPlayer = PlaybackEngine()

        super.init()

        self.audioPlayer.onEvent = { [weak self] in self?.handle($0) }
        self.audioPlayer.volume = volume
        self.audioPlayer.effects = AudioEffects(defaults: .standard)
        self.effects = audioPlayer.effects

        syncProgressTimer()
        observeRepeatModeForLookahead()
    }

    isolated deinit {
        deferredStartTask?.cancel()
        artworkEnrichmentTask?.cancel()
        audioPlayer.stop()
        progressUpdateTimer?.cancel()
    }

    // MARK: - Playback Controls

    /// Whether playback is on: the engine plays, or Play is latched while a
    /// restored track loads. The engine's live state, never the cached
    /// `isPlaying`, which a missed engine event can leave stale: a toggle
    /// that read the cache restarted a playing track instead of pausing it.
    var isPlaybackOn: Bool {
        audioPlayer.state == .playing || pendingStart == .playWhenLoaded
    }

    func togglePlayPause() {
        if isPlaybackOn {
            pause()
        } else {
            play()
        }
    }

    /// Starts or resumes playback. Does nothing while it is already on.
    func play() {
        guard !isPlaybackOn else {
            syncTransportState()
            return
        }
        if audioPlayer.state == .paused {
            // A loaded, paused session always just resumes. Checked first because the
            // full track is fetched asynchronously after every advance and jump, so it
            // is briefly nil for a track that is perfectly resumable. isPlaying follows
            // the engine's state callback: setting it here would stick on "playing"
            // when the resume does not take.
            audioPlayer.resume()
        } else if let fullTrack = currentFullTrack, let track = currentTrack {
            startPlayback(of: fullTrack, lightweightTrack: track)
        } else if currentTrack != nil {
            // Restored track still loading; resume() would no-op, so latch the intent
            pendingStart = .playWhenLoaded
        } else {
            audioPlayer.resume()
        }
        syncTransportState()
    }

    /// Pauses playback, including a Play latched while a restored track loads.
    func pause() {
        cancelDeferredQueueStart()
        pendingStart = .none
        audioPlayer.pause()
        syncTransportState()
    }

    /// Re-reads the play/pause state from the engine. `isPlaying` is only a
    /// cache of it for the buttons; every engine callback, every command,
    /// active progress ticks, and app activation (`refreshAfterReturningToForeground`
    /// on both iOS and macOS) end here so a missed engine event self-heals while
    /// keeping idle/paused timers completely suspended. A correction re-publishes
    /// the lock-screen tile too, whose rate came from the same missed event.
    func syncTransportState(engineState: AudioPlayerState? = nil) {
        let engine = engineState ?? audioPlayer.state
        guard let shown = resolvedPlayingState(for: engine), shown != isPlaying else { return }
        isPlaying = shown
    }

    private func resolvedPlayingState(for engine: AudioPlayerState) -> Bool? {
        switch engine {
        case .playing:
            return true
        case .paused, .stopped:
            // A restore-resume settles in `.paused` right before it plays.
            switch pendingStart {
            case .none: return false
            case .playWhenLoaded: return true
            case .resumeWhenPaused(let entryId, _): return entryId == currentEntryId
            }
        case .ready:
            // Loading: the next callback settles it.
            return nil
        }
    }
}

extension PlaybackManager {
    private var shouldRunProgressTimer: Bool {
        isPlaying || audioPlayer.state == .playing || pendingStart != .none
    }

    /// Runs the progress sampler only while playback is active (or resuming).
    /// Idle and paused states cancel the timer completely for zero wakeups.
    func syncProgressTimer() {
        let desiredInterval: Double = fineSamplingConsumers > 0 ? 0.5 : 1
        if playbackProgressState.sampleInterval != desiredInterval {
            playbackProgressState.sampleInterval = desiredInterval
        }

        guard shouldRunProgressTimer else {
            progressUpdateTimer?.cancel()
            progressUpdateTimer = nil
            progressTimerInterval = 0
            return
        }

        guard progressUpdateTimer == nil || progressTimerInterval != desiredInterval else { return }
        startProgressUpdateTimer(interval: desiredInterval)
    }

    private func startProgressUpdateTimer(interval seconds: Double) {
        progressUpdateTimer?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let leewayMs = seconds < 1 ? 50 : 100
        timer.schedule(
            deadline: .now() + .milliseconds(Int(seconds * 1000)),
            repeating: .milliseconds(Int(seconds * 1000)),
            leeway: .milliseconds(leewayMs)
        )

        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.healTransportState()
            guard self.audioPlayer.state == .playing else {
                self.syncProgressTimer()
                return
            }
            let sampled = self.audioPlayer.currentPlaybackProgress
            self.currentTime = sampled
            self.watchProgressForFreeze(sampled)
            // No Now Playing work here - the engine anchors elapsed and rate itself.
        }

        timer.resume()
        progressUpdateTimer = timer
        progressTimerInterval = seconds
    }

    /// Switches progress sampling to 0.5s while a lyrics view is visible (ref-counted
    /// across main window and mini player) and back to 1s otherwise.
    func setFineProgressSampling(_ enabled: Bool) {
        let wasFine = fineSamplingConsumers > 0
        fineSamplingConsumers = max(0, fineSamplingConsumers + (enabled ? 1 : -1))
        guard (fineSamplingConsumers > 0) != wasFine else { return }
        syncProgressTimer()
    }
}
