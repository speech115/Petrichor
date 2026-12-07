//
// PlaybackEngine
//
// The app-facing playback object is the platform's concrete backend; the
// `PlaybackBackend` protocol keeps the two surfaces identical, and the backend
// reports everything it does as one `PlaybackEvent` stream.
//

import Foundation

#if os(macOS)
typealias PlaybackEngine = CrescendoPlaybackBackend
#else
typealias PlaybackEngine = AVQueuePlayerBackend
#endif

public enum AudioPlayerState {
    case ready
    case playing
    case paused
    case stopped
}

public enum AudioPlayerStopReason {
    case eof
    case userAction
    case error
}

public enum AudioPlayerError: Error {
    case fileNotFound
    case invalidFormat
    case engineError(Error)
    case seekError
    case invalidState

    var localizedDescription: String {
        switch self {
        case .fileNotFound: "Audio file not found"
        case .invalidFormat: "Unsupported audio format"
        case .engineError(let error): "Audio engine error: \(error.localizedDescription)"
        case .seekError: "Failed to seek to position"
        case .invalidState: "Invalid player state for this operation"
        }
    }
}

public struct AudioEntryId: Hashable {
    public let id: String

    public init(id: String) {
        self.id = id
    }

    // Entry ids only have to be unique within a session, so a counter is enough -
    // and a whole library queued at once mints one per track.
    @MainActor private static var nextValue: UInt64 = 0

    /// A new identity, distinct from every other in this session. Main-thread only,
    /// which every queue mutation already is.
    @MainActor
    public static func fresh() -> AudioEntryId {
        nextValue &+= 1
        return AudioEntryId(id: "e\(nextValue)")
    }
}

/// One entry in the engine's queue. Identity is the `entryId`, never the URL: the
/// same file queued twice is two entries, which is how repeat-one is expressed.
public struct QueueEntry {
    public let entryId: AudioEntryId
    public let url: URL
}

/// The descriptive half of the system Now Playing tile. The engine owns the
/// dynamic half - duration, elapsed time, rate - and publishes the merged result.
public struct NowPlayingMetadata {
    public var title: String?
    public var artist: String?
    public var albumTitle: String?
    public var albumArtist: String?
    public var genre: String?
    /// Encoded image bytes; the engine decodes and caches them.
    public var artworkData: Data?
}

/// Everything a backend reports. Delivered on the main actor, in order.
enum PlaybackEvent {
    case started(AudioEntryId)
    case stateChanged(from: AudioPlayerState, to: AudioPlayerState)
    case finished(AudioEntryId, AudioPlayerStopReason)
    case failed(AudioPlayerError)
    /// The engine dropped an undecodable entry and primed the one after it.
    case skipped(AudioEntryId)
}

/// The surface both platform backends implement.
@MainActor
protocol PlaybackBackend: AnyObject {
    var onEvent: (PlaybackEvent) -> Void { get set }

    var volume: Float { get set }
    var effects: AudioEffects { get set }
    var state: AudioPlayerState { get }
    var currentPlaybackProgress: Double { get }
    var duration: Double { get }

    /// The backend's queue, in order: played, current, then upcoming.
    var queue: [AudioEntryId] { get }
    func queueIndex(of entryId: AudioEntryId) -> Int?
    /// Whether an entry is queued after the one now loaded.
    var hasQueuedSuccessor: Bool { get }

    func pause()
    func resume()
    func stop()
    @discardableResult
    func seek(to time: Double) -> Bool

    /// Installs `entries` as the queue and starts the one at `index`. This is the
    /// only queue call that (re)starts playback; every other mutation leaves the
    /// playing entry alone.
    func setQueue(_ entries: [QueueEntry], startingAt index: Int, startPaused: Bool)
    func insert(_ entry: QueueEntry, at index: Int)
    func append(_ entry: QueueEntry)
    /// Queues `entry` directly after the current one, making it the gapless successor.
    func insertNext(_ entry: QueueEntry)
    func move(from: Int, to: Int)
    func removeQueueEntry(at index: Int)
    func removeQueueEntry(id: AudioEntryId)
    func clearQueue()
    /// Plays the queue entry at `index`, keeping the rest of the queue intact.
    func playQueueEntry(at index: Int, startPaused: Bool)
    /// Shuffles the entries after the current one, leaving played and current in place.
    func shuffleQueue()

    /// Metadata for the playing track; the backend publishes the system Now
    /// Playing tile from it. `nil` clears it.
    func setNowPlayingMetadata(_ metadata: NowPlayingMetadata?)
}
