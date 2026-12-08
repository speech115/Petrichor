import Combine
import Foundation
import GRDB
import Testing
@testable import Petrichor

// Characterization of `PlaylistManager` against a throwaway database: M3U
// import and export, regular playlist edits, smart playlist refresh, and the
// narrow observation objects the iOS screens subscribe to.

@MainActor
private final class PlaylistLibrary {
    let manager = PlaylistManager()
    let library: LibraryManager
    let directory: URL

    init() throws {
        let (database, directory) = try makeTestDatabaseManager()
        self.directory = directory
        library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        manager.setLibraryManager(library)
    }

    var database: DatabaseManager { library.databaseManager }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Track rows named `<title>.mp3`, returned in the given order.
    func insertTracks(_ titles: [String]) async throws -> [Track] {
        let ids = try await database.dbQueue.write { db in
            try titles.map { title in
                try #require(try insertTestTrack(db, file: "\(title).mp3", title: title, artist: "Artist").trackId)
            }
        }
        let byId = Dictionary(uniqueKeysWithValues: database.getTracks(byIds: ids).compactMap { track in
            track.trackId.map { ($0, track) }
        })
        return ids.compactMap { byId[$0] }
    }

    func playlist(named name: String) -> Playlist? {
        manager.playlists.first { $0.name == name }
    }

    func storedTitles(of playlistID: UUID) -> [String] {
        database.loadTracksForPlaylist(playlistID, populateArtwork: false).map(\.title)
    }

    func m3u(_ relativePath: String, _ content: String?) throws -> URL {
        let url = directory.appendingPathComponent("m3u/\(relativePath)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content?.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

@MainActor
private func eventually(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting for \(what)")
            return
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

// MARK: - M3U import and export

@MainActor
@Test func importReportsEveryFileAndNamesACollisionWithANumber() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    _ = try await env.insertTracks(["a", "b"])

    let urls = [
        try env.m3u("Mix.m3u", "#EXTM3U\n#EXTINF:1,A\na.mp3\nmissing.mp3\nb.mp3\n"),
        try env.m3u("Empty.m3u", "#EXTM3U\n#EXTINF:1,x\n"),
        try env.m3u("Gone.m3u", nil),
        try env.m3u("None.m3u", "x.mp3\r\ny.mp3"),
        try env.m3u("again/Mix.m3u", "b.mp3")
    ]
    let result = await env.manager.importPlaylists(from: urls)
    let files = result.results

    #expect(files.map(\.playlistName) == ["Mix", "Empty", "Gone", "None", "Mix 2"])
    #expect(files.map(\.totalTracksInFile) == [3, 0, 0, 2, 1])
    #expect(files.map(\.tracksAdded) == [2, 0, 0, 0, 1])
    #expect(files.map(\.tracksMissing) == [["missing.mp3"], [], [], ["x.mp3", "y.mp3"], []])
    #expect(files.map { $0.error?.localizedDescription } == [
        nil, "File 'Empty.m3u' contains no tracks", "Could not read file 'Gone.m3u'", nil, nil
    ])
    #expect(files.map(\.isSuccess) == [true, false, false, false, true])
    #expect(files.map(\.hasWarnings) == [true, false, false, false, false])
    #expect(files.map(\.isCompleteFailure) == [false, true, true, true, false])
    #expect(result.totalFiles == 5)
    #expect(result.successful == 1)
    #expect(result.withWarnings == 1)
    #expect(result.failed == 3)
    #expect(result.totalTracksImported == 3)
    #expect(result.totalTracksMissing == 3)

    // Only matched files become playlists; their rows land in M3U order.
    #expect(env.playlist(named: "None") == nil)
    let mix = try #require(env.playlist(named: "Mix"))
    let mix2 = try #require(env.playlist(named: "Mix 2"))
    #expect(mix.type == .regular && mix2.type == .regular)
    try await eventually("imported rows") {
        env.storedTitles(of: mix.id) == ["a", "b"] && env.storedTitles(of: mix2.id) == ["b"]
    }
    try await eventually("imported counts") {
        env.playlist(named: "Mix")?.trackCount == 2 && env.playlist(named: "Mix 2")?.trackCount == 1
    }
}

@MainActor
@Test func autoImportReplacesTheSameNamedRegularPlaylist() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    _ = try await env.insertTracks(["a", "b", "c"])

    _ = await env.manager.importPlaylists(from: [try env.m3u("Road.m3u", "a.mp3\nb.mp3")])
    let road = try #require(env.playlist(named: "Road"))
    try await eventually("first import rows") { env.storedTitles(of: road.id) == ["a", "b"] }
    let count = env.manager.playlists.count

    let result = await env.manager.importPlaylists(
        from: [try env.m3u("sync/road.m3u", "c.mp3\na.mp3")],
        replacingExisting: true
    )

    #expect(result.results.map(\.playlistName) == ["Road"])
    #expect(result.results.map(\.tracksAdded) == [2])
    #expect(env.manager.playlists.count == count)
    let replaced = try #require(env.playlist(named: "Road"))
    #expect(replaced.id == road.id)
    #expect(replaced.tracks.map(\.title) == ["c", "a"])
    #expect(replaced.trackCount == 2)
    #expect(replaced.dateModified > road.dateModified)
    try await eventually("replaced rows") { env.storedTitles(of: road.id) == ["c", "a"] }

    // Without replacing, the same file makes a numbered copy.
    let copy = await env.manager.importPlaylists(from: [try env.m3u("again/Road.m3u", "b.mp3")])
    #expect(copy.results.map(\.playlistName) == ["Road 2"])
    let road2 = try #require(env.playlist(named: "Road 2"))
    try await eventually("copy rows") { env.storedTitles(of: road2.id) == ["b"] }
}

@MainActor
@Test func exportWritesOneM3UPerPlaylistAndListsTheFailures() async throws {
    let manager = PlaylistManager()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("petrichor-export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    var song = Track(url: URL(fileURLWithPath: "/music/Song.mp3"))
    song.title = "Line\nBreak"
    song.artist = "Band"
    song.duration = 61.9
    let first = Playlist(name: "Road/Trip", tracks: [song])
    let second = Playlist(name: "Other", tracks: [song])

    let written = await manager.exportPlaylists([first, second], to: directory)
    #expect(written.totalPlaylists == 2)
    #expect(written.successful == 2)
    #expect(written.failed.isEmpty)
    let file = directory.appendingPathComponent(FilesystemUtils.sanitizeFilename("Road/Trip") + ".m3u")
    #expect(try String(contentsOf: file, encoding: .utf8) == "#EXTM3U\r\n#EXTINF:61,Band - Line Break\r\n/music/Song.mp3")

    let notADirectory = directory.appendingPathComponent("plain-file")
    try Data().write(to: notADirectory)
    let refused = await manager.exportPlaylists([first, second], to: notADirectory)
    #expect(refused.totalPlaylists == 2)
    #expect(refused.successful == 0)
    #expect(refused.failed.map(\.playlist) == ["Road/Trip", "Other"])
}

// MARK: - Regular playlists

@MainActor
@Test func regularPlaylistEditsReachMemoryAndTheDatabase() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    let tracks = try await env.insertTracks(["a", "b", "c", "d"])
    let (a, b, c, d) = (tracks[0], tracks[1], tracks[2], tracks[3])

    let created = env.manager.createPlaylist(name: "Edit")
    #expect(env.manager.playlists.last?.id == created.id)
    try await eventually("saved playlist") { env.database.loadAllPlaylists().contains { $0.id == created.id } }

    // Cold (tracks not loaded): only the count moves.
    #expect(await env.manager.addTracksToPlaylist(tracks: [a, b, c], playlistID: created.id))
    #expect(env.playlist(named: "Edit")?.tracks.isEmpty == true)
    #expect(env.playlist(named: "Edit")?.trackCount == 3)
    #expect(env.storedTitles(of: created.id) == ["a", "b", "c"])

    await env.manager.loadPlaylistTracks(for: created.id)
    #expect(env.playlist(named: "Edit")?.tracks.map(\.title) == ["a", "b", "c"])

    // Hot: only the new rows are appended, with a fresh dateAdded.
    let beforeAppend = Date()
    #expect(await env.manager.addTracksToPlaylist(tracks: [b, d], playlistID: created.id))
    #expect(env.playlist(named: "Edit")?.tracks.map(\.title) == ["a", "b", "c", "d"])
    #expect(env.playlist(named: "Edit")?.trackCount == 4)
    #expect((env.playlist(named: "Edit")?.tracks.last?.dateAdded ?? .distantPast) >= beforeAppend)

    let ids = [d, c, b, a].compactMap(\.trackId)
    await env.manager.applyPlaylistTrackOrder(playlistID: created.id, orderedTrackIds: ids)
    #expect(env.playlist(named: "Edit")?.tracks.map(\.title) == ["d", "c", "b", "a"])
    #expect(env.storedTitles(of: created.id) == ["d", "c", "b", "a"])

    await env.manager.removeTracksFromPlaylist(tracks: [c], playlistID: created.id)
    #expect(env.playlist(named: "Edit")?.tracks.map(\.title) == ["d", "b", "a"])
    #expect(env.playlist(named: "Edit")?.trackCount == 3)
    #expect(env.storedTitles(of: created.id) == ["d", "b", "a"])

    let current = try #require(env.playlist(named: "Edit"))
    #expect(env.manager.playlistContainsTrack(a, in: current))
    #expect(!env.manager.playlistContainsTrack(c, in: current))

    env.manager.removeTrackFromPlaylist(track: b, playlistID: created.id)
    try await eventually("single removal") {
        env.playlist(named: "Edit")?.tracks.map(\.title) == ["d", "a"] && env.storedTitles(of: created.id) == ["d", "a"]
    }
    #expect(env.playlist(named: "Edit")?.trackCount == 2)

    env.manager.renamePlaylist(current, newName: "Renamed")
    #expect(env.playlist(named: "Renamed")?.id == created.id)
    try await eventually("stored rename") {
        env.database.loadAllPlaylists().first { $0.id == created.id }?.name == "Renamed"
    }

    env.manager.deletePlaylist(try #require(env.playlist(named: "Renamed")))
    #expect(env.playlist(named: "Renamed") == nil)
    try await eventually("stored delete") { !env.database.loadAllPlaylists().contains { $0.id == created.id } }
}

@MainActor
@Test func createWithTracksAndNonEditablePlaylistsAreRefused() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    let tracks = try await env.insertTracks(["a", "b"])

    let created = env.manager.createPlaylist(name: "Seeded", tracks: tracks)
    try await eventually("seeded rows") { env.storedTitles(of: created.id) == ["a", "b"] }
    try await eventually("seeded count") { env.playlist(named: "Seeded")?.trackCount == 2 }

    let smart = Playlist(name: "Smart", criteria: SmartPlaylistCriteria())
    env.manager.playlists.append(smart)
    #expect(await env.manager.addTracksToPlaylist(tracks: tracks, playlistID: smart.id) == false)
    #expect(await env.manager.addTracksToPlaylist(tracks: tracks, playlistID: UUID()) == false)
    await env.manager.removeTracksFromPlaylist(tracks: tracks, playlistID: smart.id)
    await env.manager.applyPlaylistTrackOrder(playlistID: smart.id, orderedTrackIds: tracks.compactMap(\.trackId))
    #expect(env.playlist(named: "Smart")?.tracks.isEmpty == true)

    var system = Playlist(name: "System")
    system.isUserEditable = false
    env.manager.playlists.append(system)
    env.manager.renamePlaylist(system, newName: "Changed")
    env.manager.deletePlaylist(system)
    #expect(env.playlist(named: "System") != nil)
}

@MainActor
@Test func relocatedTracksReplaceTheirQueueEntries() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    let tracks = try await env.insertTracks(["a", "b"])
    let stale = tracks.map { track -> Track in
        var copy = track
        copy.title = "stale"
        return copy
    }
    let unknown = Track(url: URL(fileURLWithPath: "/elsewhere/z.mp3"))
    env.manager.replaceCurrentQueue(stale + [unknown], index: 1)

    env.manager.reconcileRelocatedTracks()

    #expect(env.manager.currentQueue.map(\.title) == ["a", "b", unknown.title])
    #expect(env.manager.currentQueueIndex == 1)
}

// MARK: - Smart playlists

@MainActor
@Test func smartPlaylistsLoadAndRefreshAfterLibraryChanges() async throws {
    let env = try PlaylistLibrary()
    defer { env.remove() }
    _ = try await env.insertTracks(["s1", "t1", "s2"])
    let rules = [SmartPlaylistCriteria.Rule(field: "title", condition: .startsWith, value: "s")]
    let hot = Playlist(name: "Hot", criteria: SmartPlaylistCriteria(rules: rules, sortBy: "title"))
    let cold = Playlist(name: "Cold", criteria: SmartPlaylistCriteria(rules: rules))
    let frozen = Playlist(name: "Frozen", criteria: SmartPlaylistCriteria(rules: rules, autoUpdate: false))
    env.manager.playlists += [hot, cold, frozen]

    env.manager.updateSmartPlaylistCounts()
    try await eventually("auto-update counts") { env.playlist(named: "Cold")?.trackCount == 2 }
    #expect(env.playlist(named: "Hot")?.trackCount == 2)
    #expect(env.playlist(named: "Frozen")?.trackCount == 0)

    await env.manager.loadSmartPlaylistTracks(hot)
    #expect(env.playlist(named: "Hot")?.tracks.map(\.title) == ["s1", "s2"])

    await env.manager.loadSmartPlaylistTracks(frozen)
    #expect(env.playlist(named: "Frozen")?.tracks.isEmpty == true)

    _ = try await env.insertTracks(["s0"])
    env.manager.updateSmartPlaylists()
    try await eventually("hot refresh") { env.playlist(named: "Hot")?.tracks.map(\.title) == ["s0", "s1", "s2"] }
    try await eventually("cold count") { env.playlist(named: "Cold")?.trackCount == 3 }
    #expect(env.playlist(named: "Hot")?.trackCount == 3)
    #expect(env.playlist(named: "Cold")?.tracks.isEmpty == true)
    #expect(env.playlist(named: "Frozen")?.trackCount == 0)
    #expect(await env.manager.countMatches(for: SmartPlaylistCriteria(rules: rules)) == 3)
    #expect(await env.manager.getPlaylistTracks(try #require(env.playlist(named: "Hot"))).count == 3)
}

// MARK: - Narrow observations

@MainActor
@Test func observationsMirrorTheManagerAndSkipIrrelevantChanges() {
    let manager = PlaylistManager()
    let track = Track(url: URL(fileURLWithPath: "/obs/a.mp3"))
    manager.isShuffleEnabled = true
    manager.repeatMode = .all
    manager.newPlaylistName = "New"
    manager.showingCreatePlaylistModal = true
    manager.tracksToAddToNewPlaylist = [track]
    manager.replaceCurrentQueue([track], index: 0)
    var listed = Playlist(name: "Listed")
    manager.playlists = [listed]

    let transport = PlaylistTransportObservation(manager: manager)
    let creation = PlaylistCreatePresentationObservation(manager: manager)
    let queue = PlaylistQueueObservation(manager: manager)
    let catalog = PlaylistMetadataObservation(manager: manager)
    let single = SinglePlaylistObservation(playlistID: listed.id, manager: manager)
    #expect(transport.isShuffleEnabled && transport.repeatMode == .all)
    #expect(creation.isPresented && creation.playlistName == "New" && creation.tracksToAdd == [track])
    #expect(queue.currentQueue == [track] && queue.currentQueueIndex == 0)
    #expect(catalog.playlists.map(\.id) == [listed.id])
    #expect(single.playlist?.id == listed.id)

    var changes: [String: Int] = [:]
    var bag: Set<AnyCancellable> = []
    for (name, publisher) in [
        ("transport", transport.objectWillChange),
        ("creation", creation.objectWillChange),
        ("queue", queue.objectWillChange),
        ("catalog", catalog.objectWillChange),
        ("single", single.objectWillChange)
    ] {
        publisher.sink { changes[name, default: 0] += 1 }.store(in: &bag)
    }

    manager.isShuffleEnabled = true
    manager.repeatMode = .all
    manager.currentQueueIndex = 0
    #expect(changes["transport"] == nil && changes["queue"] == nil, "same values do not republish")

    manager.repeatMode = .one
    manager.isShuffleEnabled = false
    #expect(transport.repeatMode == .one && !transport.isShuffleEnabled)
    #expect(changes["transport"] == 2)

    manager.showingCreatePlaylistModal = false
    manager.newPlaylistName = "Other"
    #expect(!creation.isPresented && creation.playlistName == "Other")

    manager.addToQueue(Track(url: URL(fileURLWithPath: "/obs/b.mp3")))
    #expect(queue.currentQueue.count == 2)

    let other = Playlist(name: "Other")
    manager.playlists.append(other)
    #expect(catalog.playlists.count == 2)
    #expect(changes["single"] == nil, "another playlist's edit leaves the open one alone")

    let catalogChanges = changes["catalog"]
    listed.tracks = [track]
    manager.playlists[0] = listed
    #expect(single.playlist?.tracks == [track])
    manager.playlists[0].tracks = [track]
    #expect(changes["catalog"] == catalogChanges, "a lazy track load does not redraw the catalog")
}

// MARK: - Sort preferences

@MainActor
@Suite(.serialized)
struct PlaylistSortPreferenceTests {
    private static let keys = ["playlistSortFields", "playlistSortAscending", "playlistSortCriteria"]

    /// Runs `body` against empty sort keys and puts the host's values back.
    private func withCleanDefaults(_ body: () throws -> Void) rethrows {
        let saved = Self.keys.map { UserDefaults.standard.data(forKey: $0) }
        defer {
            for (key, value) in zip(Self.keys, saved) {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
        Self.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        try body()
    }

    @Test func preferencesPersistAsJSONKeyedByPlaylistID() throws {
        try withCleanDefaults {
            let id = UUID()
            let first = PlaylistSortManager()
            #expect(first.getSortField(for: id) == .dateAdded)
            #expect(first.getSortAscending(for: id))
            #expect(!first.hasSortPreference(for: id))

            first.setSortField(.title, for: id)
            first.setSortAscending(false, for: id)
            #expect(first.getSortField(for: id) == .title)
            #expect(!first.getSortAscending(for: id))
            #expect(first.hasSortPreference(for: id))

            let fields = try JSONDecoder().decode(
                [String: String].self,
                from: try #require(UserDefaults.standard.data(forKey: "playlistSortFields"))
            )
            let ascending = try JSONDecoder().decode(
                [String: Bool].self,
                from: try #require(UserDefaults.standard.data(forKey: "playlistSortAscending"))
            )
            #expect(fields == [id.uuidString: "title"])
            #expect(ascending == [id.uuidString: false])

            let relaunched = PlaylistSortManager()
            #expect(relaunched.getSortField(for: id) == .title)
            #expect(relaunched.hasSortPreference(for: id))
            // Base behaviour, not a requirement: loading the fields saves both
            // maps before the directions are read, so a stored direction is
            // wiped on every launch. Flip this when that is fixed.
            #expect(relaunched.getSortAscending(for: id))
        }
    }

    @Test func theLegacyCriteriaKeyMovesToTheFieldsKey() throws {
        try withCleanDefaults {
            let id = UUID()
            let legacy = try JSONEncoder().encode([id.uuidString: "custom"])
            UserDefaults.standard.set(legacy, forKey: "playlistSortCriteria")

            let manager = PlaylistSortManager()

            #expect(manager.getSortField(for: id) == .custom)
            #expect(UserDefaults.standard.data(forKey: "playlistSortCriteria") == nil)
        }
    }
}
