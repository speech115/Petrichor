import Foundation
import MediaPlayer
import GRDB
import Testing
@testable import Petrichor

// Regressions for the queue/restore state machines (docs/state-machines.md,
// SM-2 and SM-3). Each test names the invariant it guards. Nested under
// `PlaybackTests` so it runs serially with the other suites that touch the
// process-wide audio session and the saved-state UserDefaults keys.

/// Silent tracks written under the library root and inserted as database
/// rows, removed again by `cleanUp()`.
@MainActor
private struct TrackFixture {
    let database: DatabaseManager
    let folderURL: URL
    let folderID: Int64
    let tracks: [Track]

    static let savedKeys = ["SavedPlaybackState", "SavedPlaybackUIState", "SavedPlaybackPosition"]

    init(count: Int, seconds: Int = 4) async throws {
        let database = try DatabaseManager()
        let folderURL = LibraryPathStore.libraryRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let urls = try (0..<count).map { index in
            let url = folderURL.appendingPathComponent("Track \(index).wav")
            try FileManager.default.moveItem(at: try makeSilentWAV(seconds: seconds), to: url)
            return url
        }
        let (folderID, tracks) = try await database.dbQueue.write { db -> (Int64, [Track]) in
            try Folder(url: folderURL).insert(db)
            let folderID = db.lastInsertedRowID
            var tracks: [Track] = []
            for (index, url) in urls.enumerated() {
                var full = FullTrack(url: url)
                full.folderId = folderID
                full.title = "Track \(index)"
                full.duration = Double(seconds)
                try full.insert(db)
                tracks.append(try #require(try Track.filter(Track.Columns.trackId == db.lastInsertedRowID).fetchOne(db)))
            }
            return (folderID, tracks)
        }
        self.database = database
        self.folderURL = folderURL
        self.folderID = folderID
        self.tracks = tracks
    }

    func cleanUp() {
        try? database.dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "DELETE FROM tracks WHERE folder_id = ?", arguments: [folderID])
            try db.execute(sql: "DELETE FROM folders WHERE id = ?", arguments: [folderID])
        }
        try? FileManager.default.removeItem(at: folderURL)
    }

    /// The managers wired the way `AppCoordinator` wires them, without its
    /// launch restoration.
    func makeManagers() -> (PlaylistManager, PlaybackManager) {
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let playlists = PlaylistManager()
        let playback = PlaybackManager(libraryManager: library, playlistManager: playlists)
        playlists.setAudioPlayer(playback)
        playlists.setLibraryManager(library)
        playback.volume = 0
        return (playlists, playback)
    }

    /// Writes a saved session the way a backgrounding would, returning the old
    /// values so the test can put them back.
    static func saveSession(current: Track?, queue: [Track], index: Int, position: Double) throws -> [Data?] {
        let defaults = UserDefaults.standard
        let old = savedKeys.map { defaults.data(forKey: $0) }
        let state = PlaybackState(
            currentTrack: current, playbackPosition: position, queue: queue, currentQueueIndex: index,
            queueSource: .library, volume: 0, isMuted: true, shuffleEnabled: false, repeatMode: .off
        )
        defaults.set(try JSONEncoder().encode(state), forKey: savedKeys[0])
        if let current {
            defaults.set(try JSONEncoder().encode(state.createUIState(from: current)), forKey: savedKeys[1])
        }
        defaults.removeObject(forKey: savedKeys[2])
        return old
    }

    static func restoreDefaults(_ old: [Data?]) {
        for (key, value) in zip(savedKeys, old) {
            UserDefaults.standard.set(value, forKey: key)
        }
    }
}

@MainActor
private func waitUntil(_ timeout: Duration = .seconds(8), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
}

extension PlaybackTests {
@MainActor
struct QueueCursorTests {
    /// I-2.2: the queue cursor names the entry that plays. A restored queue
    /// whose saved index disagrees with the restored track (tracks before it
    /// vanished) must not keep the stale cursor once Play starts the track.
    @Test func playingARestoredTrackMovesTheCursorOntoIt() async throws {
        let fixture = try await TrackFixture(count: 4)
        defer { fixture.cleanUp() }
        let (playlists, playback) = fixture.makeManagers()
        defer { playback.stop() }

        playlists.replaceCurrentQueue(fixture.tracks, index: 0)
        playback.prepareTrackForRestoration(fixture.tracks[2], at: 0)
        try await waitUntil { playback.currentFullTrack != nil }
        try #require(playback.currentFullTrack != nil)

        playback.togglePlayPause()

        #expect(playback.currentTrack?.id == fixture.tracks[2].id)
        #expect(playlists.currentQueueIndex == playback.mirroredQueuePosition)
        #expect(playlists.currentQueueIndex == 2, "Next must follow the restored track, not the stale cursor")
    }

    /// I-2.2: shuffling before the first Play (no engine queue yet) keeps the
    /// restored track current, the way the engine-side shuffle keeps the
    /// playing one in place.
    @Test func shuffleBeforeTheFirstPlayKeepsTheRestoredTrackCurrent() async throws {
        let fixture = try await TrackFixture(count: 30)
        defer { fixture.cleanUp() }
        let (playlists, playback) = fixture.makeManagers()
        defer { playback.stop() }

        let restored = fixture.tracks[17]
        playlists.replaceCurrentQueue(fixture.tracks, index: 17)
        playback.prepareTrackForRestoration(restored, at: 0)
        try await waitUntil { playback.currentFullTrack != nil }

        playlists.toggleShuffle()

        #expect(Set(playlists.currentQueue.map(\.id)) == Set(fixture.tracks.map(\.id)))
        #expect(playlists.currentQueue[playlists.currentQueueIndex].id == restored.id)

        playback.togglePlayPause()
        #expect(playlists.currentQueueIndex == playback.mirroredQueuePosition)
        #expect(playlists.currentQueue[playlists.currentQueueIndex].id == restored.id)
    }
}

@MainActor
struct RestorationRaceTests {
    enum SavedSession: CaseIterable {
        /// A valid session: restoration would apply it.
        case restorable
        /// A session whose queue is gone: restoration discards it.
        case discarded
    }

    /// I-3.3: a track the user starts while restoration is still waiting for
    /// the library stays the playing track, queue and tile included.
    @Test(arguments: SavedSession.allCases)
    func restorationNeverReplacesATrackTheUserStarted(_ session: SavedSession) async throws {
        let fixture = try await TrackFixture(count: 3)
        defer { fixture.cleanUp() }
        let saved: (current: Track, queue: [Track])
        switch session {
        case .restorable:
            saved = (fixture.tracks[0], [fixture.tracks[0], fixture.tracks[1]])
        case .discarded:
            var gone = Track(url: LibraryPathStore.libraryRoot.appendingPathComponent("gone/missing.wav"))
            gone.trackId = 9_000_000_001
            gone.title = "Gone"
            saved = (gone, [gone])
        }
        let old = try TrackFixture.saveSession(current: saved.current, queue: saved.queue, index: 0, position: 1)
        defer { TrackFixture.restoreDefaults(old) }

        let coordinator = AppCoordinator()
        let playback = coordinator.playbackManager
        let playlists = coordinator.playlistManager
        defer { playback.stop() }

        let chosen = fixture.tracks[2]
        playlists.playTrack(chosen, fromTracks: [chosen])
        #expect(playback.currentTrack?.id == chosen.id)

        coordinator.restorePlaybackState()
        try await waitUntil(.seconds(5)) { playback.currentTrack?.id != chosen.id }

        #expect(playback.currentTrack?.id == chosen.id, "restoration replaced the track the user started")
        #expect(playlists.currentQueue.map(\.id) == [chosen.id])
        #expect(playlists.currentQueueIndex == playback.mirroredQueuePosition)
    }

    /// I-3.1 / I-3.2: when the saved current track is not in the restored
    /// queue, the temporary tile goes away instead of latching Play forever.
    @Test func restorationWithoutItsCurrentTrackDropsTheTemporaryTile() async throws {
        let fixture = try await TrackFixture(count: 3)
        defer { fixture.cleanUp() }
        let queue = [fixture.tracks[0], fixture.tracks[1]]
        let old = try TrackFixture.saveSession(current: fixture.tracks[2], queue: queue, index: 1, position: 1)
        defer { TrackFixture.restoreDefaults(old) }

        let coordinator = AppCoordinator()
        let playback = coordinator.playbackManager
        defer { playback.stop() }
        #expect(playback.currentTrack != nil && playback.currentTrack?.trackId == nil, "the temporary tile shows first")

        coordinator.restorePlaybackState()
        try await waitUntil { coordinator.playlistManager.currentQueue.count == queue.count }
        try #require(coordinator.playlistManager.currentQueue.count == queue.count)
        try await waitUntil(.seconds(1)) { false }

        #expect(playback.currentTrack == nil || playback.currentTrack?.trackId != nil, "temporary tile outlived restoration")

        playback.togglePlayPause()
        try await waitUntil(.seconds(3)) { playback.audioPlayer.state == .playing }
        #expect(!playback.isPlaying || playback.audioPlayer.state == .playing, "Play latched over silence")
    }
}
}

// MARK: - Transport state: the engine is the source of truth

/// `PlaybackManager.isPlaying` is the cache the play/pause buttons draw from;
/// the engine's state is what actually plays. A missed engine event leaves
/// the two apart: the app shows Play over music (the reported "launch while
/// playing" bug), and a lock-screen Pause that consulted the cache did
/// nothing. These tests stale the cache on purpose and expect every command
/// and the next progress tick to go by the engine.
extension PlaybackTests {
@MainActor
struct TransportStateTests {
    /// Plays the first of `fixture`'s tracks and returns once the engine
    /// is really playing.
    private func startPlaying(_ fixture: TrackFixture) async throws -> (PlaylistManager, PlaybackManager) {
        let (playlists, playback) = fixture.makeManagers()
        playlists.replaceCurrentQueue(fixture.tracks, index: 0)
        playback.prepareTrackForRestoration(fixture.tracks[0], at: 0)
        try await waitUntil { playback.currentFullTrack != nil }
        playback.togglePlayPause()
        try await waitUntil(.seconds(30)) { playback.audioPlayer.state == .playing && playback.isPlaying }
        try #require(playback.audioPlayer.state == .playing)
        // Let the start's own queued AVFoundation events land first, so
        // nothing but the code under test can touch the cache afterwards.
        try await Task.sleep(for: .milliseconds(300))
        return (playlists, playback)
    }

    @Test func lockScreenPauseActsOnTheEngineWhenTheCachedStateIsStale() async throws {
        let fixture = try await TrackFixture(count: 2, seconds: 30)
        defer { fixture.cleanUp() }
        let (playlists, playback) = try await startPlaying(fixture)
        defer { playback.stop() }

        playback.isPlaying = false
        let status = RemoteCommandManager.perform(.pause, playback: playback, playlists: playlists)

        #expect(status == .success, "Pause refused while music plays")
        #expect(playback.audioPlayer.state == .paused, "lock-screen Pause left the music playing")
        #expect(!playback.isPlaying)
    }

    @Test func lockScreenPlayDoesNotRestartWhatAlreadyPlays() async throws {
        let fixture = try await TrackFixture(count: 2, seconds: 30)
        defer { fixture.cleanUp() }
        let (playlists, playback) = try await startPlaying(fixture)
        defer { playback.stop() }
        let entry = playback.currentEntryId

        playback.isPlaying = false
        _ = RemoteCommandManager.perform(.play, playback: playback, playlists: playlists)

        #expect(playback.audioPlayer.state == .playing)
        #expect(playback.currentEntryId == entry, "Play over playing music rebuilt the queue")
        #expect(playback.isPlaying, "Play left the button on Play over playing music")
    }

    @Test func lockScreenStarTogglesTheCurrentTrackAndFollowsIt() async throws {
        let fixture = try await TrackFixture(count: 2, seconds: 30)
        defer { fixture.cleanUp() }
        let (playlists, playback) = try await startPlaying(fixture)
        defer { playback.stop() }
        playback.connectRemoteCommandCenter()
        let star = MPRemoteCommandCenter.shared().likeCommand
        #expect(star.isEnabled)
        #expect(!star.isActive)

        #expect(RemoteCommandManager.toggleFavorite(playback: playback, playlists: playlists) == .success)
        try await waitUntil { star.isActive }
        #expect(playback.currentTrack?.isFavorite == true)

        #expect(RemoteCommandManager.toggleFavorite(playback: playback, playlists: playlists) == .success)
        try await waitUntil { !star.isActive }
        #expect(playback.currentTrack?.isFavorite == false)
    }

    @Test func inAppPlayPauseOverAStaleStatePausesInsteadOfRestarting() async throws {
        let fixture = try await TrackFixture(count: 2, seconds: 30)
        defer { fixture.cleanUp() }
        let (_, playback) = try await startPlaying(fixture)
        defer { playback.stop() }

        playback.isPlaying = false
        playback.togglePlayPause()

        #expect(playback.audioPlayer.state == .paused, "the shown Play button restarted the track instead of pausing it")
    }

    @Test func aStaleStateHealsFromTheEngineWithinAProgressTick() async throws {
        let fixture = try await TrackFixture(count: 2, seconds: 30)
        defer { fixture.cleanUp() }
        let (_, playback) = try await startPlaying(fixture)
        defer { playback.stop() }

        playback.isPlaying = false
        try await waitUntil(.seconds(3)) { playback.isPlaying }

        #expect(playback.isPlaying, "the app kept showing Play over playing music")
        #expect(playback.audioPlayer.state == .playing)
    }
}

@MainActor
struct CompactPersistenceAndRestoreTests {
    @Test func compactV2PlaybackPayloadFor2193TracksIsUnder20KBAndDropsInlineArtwork() throws {
        let tracks: [Track] = (0..<2_193).map { index in
            var track = Track(url: URL(fileURLWithPath: "/Users/example/Music/Artist/Album/Track \(index) - Long.flac"))
            track.trackId = Int64(index + 1)
            track.albumId = Int64((index / 12) + 1)
            track.title = "Track \(index)"
            return track
        }
        var current = tracks[0]
        current.albumArtworkData = Data(repeating: 0xAA, count: 64_506)
        let state = PlaybackState(
            currentTrack: current, playbackPosition: 42.5, queue: tracks, currentQueueIndex: 0,
            queueSource: .library, volume: 0.8, isMuted: false, shuffleEnabled: false, repeatMode: .off
        )
        let uiState = try #require(state.createUIState(from: current))
        let total = try JSONEncoder().encode(state).count + JSONEncoder().encode(uiState).count
            + JSONEncoder().encode(AppCoordinator.PlaybackPositionMark(trackId: 1, position: 42.5)).count
        #expect(state.version == 2 && state.queueTrackPaths.isEmpty && state.queueTrackIds.count == 2_193)
        #expect(uiState.artworkData == nil && uiState.trackId == 1 && uiState.albumId == 1 && total < 20_480)
    }

    @Test func legacyV1PlaybackStateAndUIStateDecodeCleanly() throws {
        let v1Dict: [String: Any] = [
            "version": 1, "currentTrackPath": "folder/track1.mp3", "currentTrackId": 10, "playbackPosition": 12.5,
            "trackDuration": 240.0, "queueTrackPaths": ["folder/track1.mp3", "folder/track2.mp3"],
            "queueTrackIds": [10, 11], "currentQueueIndex": 0, "queueSource": "library", "volume": 0.7,
            "isMuted": false, "shuffleEnabled": false, "repeatMode": "all",
            "savedDate": Date().timeIntervalSinceReferenceDate, "appVersion": "1.7.2"
        ]
        let state = try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: v1Dict))
        #expect(state.version == 1 && state.queueTrackPaths == ["folder/track1.mp3", "folder/track2.mp3"])
        #expect(state.queueTrackIds == [10, 11] && state.currentTrackPath == "folder/track1.mp3")
        let uiDict: [String: Any] = [
            "trackTitle": "Legacy", "trackArtist": "Artist", "trackAlbum": "Album",
            "artworkData": Data([1, 2, 3]).base64EncodedString(),
            "playbackPosition": 12.5, "trackDuration": 240.0, "volume": 0.7
        ]
        let uiState = try JSONDecoder().decode(PlaybackUIState.self, from: JSONSerialization.data(withJSONObject: uiDict))
        #expect(uiState.trackTitle == "Legacy" && uiState.trackId == nil && uiState.artworkData == Data([1, 2, 3]))
    }
    @Test func emptyQueueRestorationDiscardsInsteadOfDividingByZero() async throws {
        let fixture = try await TrackFixture(count: 2)
        defer { fixture.cleanUp() }
        let old = try TrackFixture.saveSession(current: fixture.tracks[0], queue: [], index: 0, position: 1)
        defer { TrackFixture.restoreDefaults(old) }
        let coordinator = AppCoordinator()
        defer { coordinator.playbackManager.stop() }
        #expect(coordinator.hadFoldersAtStartup)
        try await waitUntil(.seconds(5)) { UserDefaults.standard.data(forKey: "SavedPlaybackState") == nil && !coordinator.isRestoringPlayback }
        #expect(UserDefaults.standard.data(forKey: "SavedPlaybackState") == nil && coordinator.playlistManager.currentQueue.isEmpty)
    }
    @Test func restorationAwaitsFolderAccessResolutionTaskBeforeCheckingReadability() async throws {
        let fixture = try await TrackFixture(count: 2)
        defer { fixture.cleanUp() }
        let old = try TrackFixture.saveSession(current: fixture.tracks[0], queue: fixture.tracks, index: 0, position: 3)
        defer { TrackFixture.restoreDefaults(old) }
        let coordinator = AppCoordinator()
        defer { coordinator.playbackManager.stop() }
        try await waitUntil(.seconds(8)) { coordinator.playbackManager.currentFullTrack != nil && !coordinator.isRestoringPlayback }
        #expect(coordinator.playlistManager.currentQueue.count == 2 && coordinator.playbackManager.restoredPosition == 3)
        #expect(coordinator.playbackManager.currentTrack?.trackId == fixture.tracks[0].trackId)
    }
    @Test func restoreUIStateEnrichesArtworkAsyncWithoutInlineData() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cover = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let track = try await database.dbQueue.write { db -> Track in
            try Folder(url: directory).insert(db)
            var full = FullTrack(url: directory.appendingPathComponent("cover.mp3"))
            full.folderId = db.lastInsertedRowID
            full.title = "Covered"
            full.trackArtworkData = cover
            try full.insert(db)
            return try #require(try Track.filter(Track.Columns.trackId == db.lastInsertedRowID).fetchOne(db))
        }
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let playback = PlaybackManager(libraryManager: library, playlistManager: PlaylistManager())
        let state = PlaybackState(
            currentTrack: track, playbackPosition: 7, queue: [track], currentQueueIndex: 0,
            queueSource: .library, volume: 0.5, isMuted: false, shuffleEnabled: false, repeatMode: .off
        )
        playback.restoreUIState(try #require(state.createUIState(from: track)))
        #expect(playback.currentTrack?.trackId == nil)
        try await waitUntil(.seconds(5)) { playback.currentTrack?.albumArtworkData == cover }
        #expect(playback.currentTrack?.albumArtworkData == cover)
    }
}
}
