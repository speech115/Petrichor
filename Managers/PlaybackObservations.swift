import Combine
import Foundation
import Observation

/// Fine-grained `@Observable` projection for track rows (title weight + playing
/// indicator). Replaces per-row `@ObservedObject var playbackManager` so visible
/// list cells add zero Combine subscriptions and ignore volume/artwork/progress
/// publications.
@Observable
@MainActor
final class PlaybackRowObservation {
    private(set) var currentTrackID: Int64?
    private(set) var currentTrackPath: String?
    private(set) var isPlaying: Bool = false

    func update(track: Track?) {
        let newID = track?.trackId
        let newPath = track?.url.path
        if currentTrackID != newID { currentTrackID = newID }
        if currentTrackPath != newPath { currentTrackPath = newPath }
    }

    func update(isPlaying: Bool) {
        if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
    }

    func isCurrent(_ track: Track) -> Bool {
        if let trackID = track.trackId, let currentTrackID {
            return currentTrackID == trackID
        }
        guard let currentTrackPath else { return false }
        return currentTrackPath == track.url.path
    }
}

@MainActor
final class PlaybackAvailabilityObservation: ObservableObject {
    @Published private(set) var hasCurrentTrack: Bool
    private var subscription: AnyCancellable?

    init(manager: PlaybackManager) {
        hasCurrentTrack = manager.currentTrack != nil
        subscription = manager.$currentTrack
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] in self?.hasCurrentTrack = $0 }
    }
}

/// Narrow publisher for player surfaces that render track identity and the
/// play/pause state without observing volume, restoration, or manager commands.
@MainActor
final class PlaybackPresentationObservation: ObservableObject {
    @Published private(set) var currentTrack: Track?
    @Published private(set) var isPlaying: Bool
    /// The cover to draw; see `PlaybackManager.nowPlayingArtwork`.
    @Published private(set) var artwork: NowPlayingArtworkHold.Shown?
    private var subscriptions: Set<AnyCancellable> = []

    init(manager: PlaybackManager) {
        currentTrack = manager.currentTrack
        isPlaying = manager.isPlaying
        artwork = manager.nowPlayingArtwork.shown

        manager.$nowPlayingArtwork
            .map(\.shown)
            .removeDuplicates()
            .sink { [weak self] in self?.artwork = $0 }
            .store(in: &subscriptions)

        manager.$currentTrack
            .sink { [weak self] in self?.currentTrack = $0 }
            .store(in: &subscriptions)
        manager.$isPlaying
            .removeDuplicates()
            .sink { [weak self] in self?.isPlaying = $0 }
            .store(in: &subscriptions)
    }
}
