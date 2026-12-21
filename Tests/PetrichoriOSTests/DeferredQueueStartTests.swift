import Foundation
import GRDB
import Testing
@testable import Petrichor

@MainActor
@Suite(.serialized)
struct DeferredQueueStartTests {
    private func insertBookmarkedFolder(at url: URL, in database: DatabaseManager) async throws -> Folder {
        let bookmark = try url.bookmarkData(
            options: LibraryPathStore.bookmarkCreationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try await database.dbQueue.write { db in
            try Folder(url: url).insert(db)
            try db.execute(
                sql: "UPDATE folders SET bookmark_data = ? WHERE id = ?",
                arguments: [bookmark, db.lastInsertedRowID]
            )
        }
        return try #require(database.getAllFolders().first)
    }

    private func insertPlainFolder(at url: URL, in database: DatabaseManager) async throws -> Folder {
        var folder = Folder(url: url)
        try await database.dbQueue.write { db in
            try folder.insert(db)
            folder.id = db.lastInsertedRowID
        }
        return folder
    }

    private func insertTracks(
        _ entries: [(url: URL, folderId: Int64?)],
        in database: DatabaseManager
    ) async throws -> [Track] {
        let ids = try await database.dbQueue.write { db -> [Int64] in
            try entries.map { entry in
                var track = FullTrack(url: entry.url)
                track.title = entry.url.deletingPathExtension().lastPathComponent
                track.folderId = entry.folderId
                try track.insert(db)
                return db.lastInsertedRowID
            }
        }
        let fetched = database.getTracks(byIds: ids)
        let byID = Dictionary(uniqueKeysWithValues: fetched.compactMap { row in row.trackId.map { ($0, row) } })
        return try ids.map { try #require(byID[$0]) }
    }

    private struct TwoQueueHarness {
        let database: DatabaseManager
        let directory: URL
        let oldFolderURL: URL
        let newFolderURL: URL
        let library: LibraryManager
        let playlistManager: PlaylistManager
        let playbackManager: PlaybackManager
        let queueA: [Track]
        let queueB: [Track]
    }

    private func makeTwoQueueHarness(relocateSecondTrackInB: Bool = false) async throws -> TwoQueueHarness {
        let (database, directory) = try makeTestDatabaseManager()
        let oldFolderURL = directory.appendingPathComponent("Old", isDirectory: true)
        let newFolderURL = directory.appendingPathComponent("New", isDirectory: true)
        let stableFolderURL = directory.appendingPathComponent("Stable", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolderURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stableFolderURL, withIntermediateDirectories: true)

        let rows = try await seedTwoQueueTracks(
            oldFolderURL: oldFolderURL,
            stableFolderURL: stableFolderURL,
            relocateSecondTrackInB: relocateSecondTrackInB,
            in: database
        )
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        await library.awaitFolderAccessResolution()
        let playlistManager = PlaylistManager()
        playlistManager.libraryManager = library
        let playbackManager = PlaybackManager(libraryManager: library, playlistManager: playlistManager)
        playlistManager.setAudioPlayer(playbackManager)

        return TwoQueueHarness(
            database: database,
            directory: directory,
            oldFolderURL: oldFolderURL,
            newFolderURL: newFolderURL,
            library: library,
            playlistManager: playlistManager,
            playbackManager: playbackManager,
            queueA: [rows[0], rows[1]],
            queueB: [rows[2], rows[3]]
        )
    }

    private func seedTwoQueueTracks(
        oldFolderURL: URL,
        stableFolderURL: URL,
        relocateSecondTrackInB: Bool,
        in database: DatabaseManager
    ) async throws -> [Track] {
        let fixtureMP3 = try makeSilentMP3(title: "Deferred Queue Song")
        defer { try? FileManager.default.removeItem(at: fixtureMP3) }

        let b1FolderURL = relocateSecondTrackInB ? oldFolderURL : stableFolderURL
        let urls = [
            stableFolderURL.appendingPathComponent("a0.mp3"),
            stableFolderURL.appendingPathComponent("a1.mp3"),
            oldFolderURL.appendingPathComponent("b0.mp3"),
            b1FolderURL.appendingPathComponent("b1.mp3"),
        ]
        for dest in urls { try FileManager.default.copyItem(at: fixtureMP3, to: dest) }

        let storedFolder = try await insertBookmarkedFolder(at: oldFolderURL, in: database)
        let stableFolder = try await insertPlainFolder(at: stableFolderURL, in: database)
        let b1FolderID = relocateSecondTrackInB ? storedFolder.id : stableFolder.id
        return try await insertTracks(
            [
                (urls[0], stableFolder.id), (urls[1], stableFolder.id),
                (urls[2], storedFolder.id), (urls[3], b1FolderID),
            ],
            in: database
        )
    }

    @Test func cancelledReloadStillInvalidatesCachesWhenFolderRelocated() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Old", isDirectory: true)
        let new = directory.appendingPathComponent("New", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let stored = try await insertBookmarkedFolder(at: old, in: database)

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        await library.awaitFolderAccessResolution()

        try FileManager.default.moveItem(at: old, to: new)
        var dummyTrack = Track(url: old.appendingPathComponent("song.mp3"))
        dummyTrack.title = "Song"
        library.discoverTracks = [dummyTrack]
        let revisionBeforeReload = library.libraryRevision

        var didInterceptCancelledTask = false
        library.onDidResolveFoldersForTesting = {
            didInterceptCancelledTask = true
            library.onDidResolveFoldersForTesting = nil
            #expect(database.getAllFolders().map(\.name) == ["New"])
            library.loadMusicLibrary()
        }

        library.loadMusicLibrary()
        await library.awaitFolderAccessResolution()

        #expect(didInterceptCancelledTask)
        #expect(library.folders.map(\.name) == ["New"])
        #expect(library.folders.map(\.id) == [stored.id])
        #expect(library.libraryRevision >= revisionBeforeReload + 2)
        #expect(library.discoverTracks.isEmpty)
    }

    @Test func reconcileRelocatedTracksPreservesOpenPlaylistTracksAndUpdatesURLs() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldFolderURL = directory.appendingPathComponent("Old", isDirectory: true)
        let newFolderURL = directory.appendingPathComponent("New", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolderURL, withIntermediateDirectories: true)

        let folder = try await insertPlainFolder(at: oldFolderURL, in: database)
        let trackRow = try #require(
            try await insertTracks([(oldFolderURL.appendingPathComponent("track.mp3"), folder.id)], in: database).first
        )
        let playlist = Playlist(name: "Open Playlist", tracks: [trackRow])
        try await database.savePlaylistAsync(playlist)

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let playlistManager = PlaylistManager()
        playlistManager.libraryManager = library
        playlistManager.playlists = [playlist]
        playlistManager.currentPlaylist = playlist
        playlistManager.replaceCurrentQueue([trackRow], index: 0)

        try FileManager.default.moveItem(at: oldFolderURL, to: newFolderURL)
        _ = try database.relocateFolder(folder, to: newFolderURL, bookmarkData: Data())
        playlistManager.reconcileRelocatedTracks()

        let expectedPath = newFolderURL.appendingPathComponent("track.mp3").path
        #expect(playlistManager.playlists.first?.tracks.first?.url.path == expectedPath)
        #expect(playlistManager.currentPlaylist?.tracks.first?.url.path == expectedPath)
        #expect(playlistManager.currentQueue.first?.url.path == expectedPath)
    }

    @Test func startQueueDefersPreRelocationTrackUntilFolderAccessResolves() async throws {
        let harness = try await makeTwoQueueHarness()
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.playlistManager.replaceCurrentQueue([harness.queueB[0]], index: 0)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask
        #expect(pendingDeferredTask != nil)
        #expect(harness.playbackManager.currentTrack == nil)

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value

        let expectedPath = harness.newFolderURL.appendingPathComponent("b0.mp3").path
        #expect(harness.playlistManager.currentQueueIndex == 0)
        #expect(harness.playlistManager.currentQueue.first?.url.path == expectedPath)
        #expect(harness.playbackManager.currentTrack?.url.path == expectedPath)
        #expect(harness.playbackManager.mirror.first?.track.url.path == expectedPath)
    }

    @Test func stopCancelsDeferredQueueStart() async throws {
        let harness = try await makeTwoQueueHarness()
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.playlistManager.replaceCurrentQueue([harness.queueB[0]], index: 0)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask
        #expect(pendingDeferredTask != nil)

        harness.playbackManager.stop()
        #expect(harness.playbackManager.deferredStartTask == nil)

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value
        #expect(harness.playbackManager.currentTrack == nil)
    }

    @Test func jumpToQueueEntryCancelsDeferredQueueStart() async throws {
        let harness = try await makeTwoQueueHarness()
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        harness.playlistManager.replaceCurrentQueue(harness.queueB, index: 1)
        harness.playbackManager.startQueue(at: 1)
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)

        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask
        #expect(pendingDeferredTask != nil)

        harness.playbackManager.jumpToQueueEntry(at: 1)
        #expect(harness.playbackManager.deferredStartTask == nil)

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)
    }

    @Test func jumpToQueueEntryRebuildsStaleMirrorWhenCancellingDeferredQueueStart() async throws {
        let harness = try await makeTwoQueueHarness()
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        harness.playlistManager.replaceCurrentQueue(harness.queueA, index: 0)
        harness.playbackManager.startQueue(at: 0)
        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.playlistManager.replaceCurrentQueue(harness.queueB, index: 0)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask

        harness.playbackManager.jumpToQueueEntry(at: 1)
        #expect(harness.playbackManager.deferredStartTask == nil)
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)
        #expect(harness.playbackManager.mirror.map(\.track.trackId) == harness.queueB.map(\.trackId))
    }

    @Test func pauseThenJumpToQueueEntryRebuildsStaleMirror() async throws {
        let harness = try await makeTwoQueueHarness()
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        harness.playlistManager.replaceCurrentQueue(harness.queueA, index: 0)
        harness.playbackManager.startQueue(at: 0)
        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.playlistManager.replaceCurrentQueue(harness.queueB, index: 0)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask
        #expect(!harness.playbackManager.hasMirroredQueue)

        harness.playbackManager.pause()
        harness.playbackManager.jumpToQueueEntry(at: 1)
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value
        #expect(harness.playbackManager.currentTrack?.trackId == harness.queueB[1].trackId)
        #expect(harness.playbackManager.mirror.map(\.track.trackId) == harness.queueB.map(\.trackId))
    }

    @Test func shuffleDuringDeferredQueueStartShufflesNewQueueAndMirrorUpdatesOnRelocation() async throws {
        let harness = try await makeTwoQueueHarness(relocateSecondTrackInB: true)
        defer {
            harness.playbackManager.audioPlayer.stop()
            try? FileManager.default.removeItem(at: harness.directory)
        }

        harness.playlistManager.replaceCurrentQueue(harness.queueA, index: 0)
        harness.playbackManager.startQueue(at: 0)
        try FileManager.default.moveItem(at: harness.oldFolderURL, to: harness.newFolderURL)
        harness.playlistManager.replaceCurrentQueue(harness.queueB, index: 0)
        harness.library.loadMusicLibrary()
        harness.playbackManager.startQueue(at: 0)
        let pendingDeferredTask = harness.playbackManager.deferredStartTask

        harness.playlistManager.shuffleCurrentQueue()
        #expect(Set(harness.playlistManager.currentQueue.compactMap(\.trackId)) == Set(harness.queueB.compactMap(\.trackId)))

        await harness.library.awaitFolderAccessResolution()
        await pendingDeferredTask?.value

        let expectedPaths = Set([
            harness.newFolderURL.appendingPathComponent("b0.mp3").path,
            harness.newFolderURL.appendingPathComponent("b1.mp3").path,
        ])
        #expect(Set(harness.playlistManager.currentQueue.map(\.url.path)) == expectedPaths)
        #expect(Set(harness.playbackManager.mirror.map(\.track.url.path)) == expectedPaths)
    }
}
