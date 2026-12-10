#if os(macOS)
import AppKit
#endif
import Combine
import Foundation
import Testing
@testable import Petrichor

#if os(iOS)
extension PlaybackTests {
@Suite("Playback CPU & Observation Performance")
struct PlaybackPerfTests {
    @MainActor
    @Test func idlePlaybackSuspendsProgressAndPositionTimers() throws {
        try PlaybackPerfAssertions.verifyIdleTimers()
    }

    @MainActor
    @Test func duplicateCurrentTimeWritesSkipRedundantPublications() throws {
        try PlaybackPerfAssertions.verifyDuplicateCurrentTimeWrites()
    }

    @MainActor
    @Test func narrowObservationsFilterPlaybackAndQueueNoise() throws {
        try PlaybackPerfAssertions.verifyNarrowObservations()
    }
}
}
#else
@Suite("Playback CPU & Observation Performance", .serialized)
struct PlaybackPerfTests {
    @MainActor
    @Test func idlePlaybackSuspendsProgressAndPositionTimers() throws {
        try PlaybackPerfAssertions.verifyIdleTimers()
    }

    @MainActor
    @Test func duplicateCurrentTimeWritesSkipRedundantPublications() throws {
        try PlaybackPerfAssertions.verifyDuplicateCurrentTimeWrites()
    }

    @MainActor
    @Test func narrowObservationsFilterPlaybackAndQueueNoise() throws {
        try PlaybackPerfAssertions.verifyNarrowObservations()
    }

    @MainActor
    @Test func nowPlayingBarsStopsAnimationsWhenDetached() {
        let bars = NowPlayingBarsView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        bars.isAnimating = true

        let detachedCount = bars.layer?.sublayers?.filter { $0.animation(forKey: "bounce") != nil }.count ?? 0
        #expect(detachedCount == 0)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(bars)
        bars.removeFromSuperview()

        let afterDetachCount = bars.layer?.sublayers?.filter { $0.animation(forKey: "bounce") != nil }.count ?? 0
        #expect(afterDetachCount == 0)
    }
}
#endif

private enum PlaybackPerfAssertions {
    private static let savedStateKeys = ["SavedPlaybackState", "SavedPlaybackUIState", "SavedPlaybackPosition"]

    private static func makeTempDatabase() throws -> (root: URL, dbManager: DatabaseManager) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-playback-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, try DatabaseManager(pool: makeTestDatabasePool(in: root)))
    }

    private static func makeSampleTracks(count: Int) -> [Track] {
        (0..<count).map { index -> Track in
            var track = Track(url: URL(fileURLWithPath: "/music/song-\(index).mp3"))
            track.trackId = Int64(index + 1)
            track.title = "Song \(index)"
            return track
        }
    }

    @MainActor
    static func verifyIdleTimers() throws {
        let defaults = UserDefaults.standard
        let priorValues = savedStateKeys.map { defaults.data(forKey: $0) }
        defer {
            for (key, value) in zip(savedStateKeys, priorValues) {
                defaults.set(value, forKey: key)
            }
        }
        let (root, dbManager) = try makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = AppCoordinator(databaseManager: dbManager, deferLaunchWork: true)
        let playback = coordinator.playbackManager

        #expect(!playback.isProgressTimerActive)
        #expect(!coordinator.isPositionMarkTimerActive)

        playback.isPlaying = true
        #expect(playback.isProgressTimerActive)
        #expect(coordinator.isPositionMarkTimerActive)

        playback.isPlaying = false
        #expect(!playback.isProgressTimerActive)
        #expect(!coordinator.isPositionMarkTimerActive)

        playback.pendingStart = .playWhenLoaded
        #expect(playback.isProgressTimerActive)
        playback.pendingStart = .none
        #expect(!playback.isProgressTimerActive)
    }

    @MainActor
    static func verifyDuplicateCurrentTimeWrites() throws {
        let (root, dbManager) = try makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }

        let library = LibraryManager(databaseManager: dbManager, deferLaunchWork: true)
        let playlists = PlaylistManager()
        let playback = PlaybackManager(libraryManager: library, playlistManager: playlists)

        var emissions = 0
        let cancellable = playback.playbackProgressState.objectWillChange.sink { emissions += 1 }
        defer { cancellable.cancel() }

        playback.currentTime = 42.0
        for _ in 0..<20 {
            playback.currentTime = 42.0
        }
        #expect(emissions == 1)

        playback.currentTime = 43.0
        #expect(emissions == 2)
    }

    @MainActor
    static func verifyNarrowObservations() throws {
        let (root, dbManager) = try makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }

        let library = LibraryManager(databaseManager: dbManager, deferLaunchWork: true)
        let playlists = PlaylistManager()
        let playback = PlaybackManager(libraryManager: library, playlistManager: playlists)
        let tracks = makeSampleTracks(count: 10)
        var samplePlaylist = Playlist(name: "Roadtrip", tracks: [])
        samplePlaylist.trackCount = tracks.count
        playlists.playlists = [samplePlaylist]

        var counts = (pm: 0, pres: 0, plm: 0, meta: 0, transport: 0)
        var bag: Set<AnyCancellable> = []
        playback.objectWillChange.sink { counts.pm += 1 }.store(in: &bag)
        playback.presentationObservation.objectWillChange.sink { counts.pres += 1 }.store(in: &bag)
        playlists.objectWillChange.sink { counts.plm += 1 }.store(in: &bag)
        playlists.metadataObservation.objectWillChange.sink { counts.meta += 1 }.store(in: &bag)
        playlists.transportObservation.objectWillChange.sink { counts.transport += 1 }.store(in: &bag)

        playback.currentTrack = tracks[0]
        playback.isPlaying = true
        for step in 1...10 { playback.volume = Float(step) * 0.08 }
        playlists.replaceCurrentQueue(tracks, index: 0)
        for index in 1...5 { playlists.currentQueueIndex = index }
        for _ in 0..<3 { playlists.playlists[0].tracks = tracks }

        #expect(counts.pm >= 12)
        #expect(counts.pres <= 3)
        #expect(counts.plm >= 9)
        #expect(counts.meta == 0)
        #expect(counts.transport == 0)
    }
}
