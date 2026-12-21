import Foundation
import GRDB
import Testing
@testable import Petrichor

/// Regression harness «петля замера» (ticket 01, снято в тикете 08): seeds a
/// database directly (no file scan) — 100 albums with ~10 KB thumbnails,
/// 1500 tracks, one playlist with 1200 positions — and asserts the invariants
/// the playlist screens rely on. During the perf phase (tickets 01–07) it
/// also printed timing medians; those prints were removed here.
///
/// The fixture intentionally has no duplicate track in the playlist: the
/// schema forbids it (composite PK `(playlist_id, track_id)` in
/// `DMSetup.createPlaylistTracksTable` + `onConflict: .ignore` in
/// `PlaylistTrack.insertMany`), so 1200 positions mean 1200 unique tracks.
@Test func playlistLoadTimingOnSeededDatabase() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-perf-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let recorder = SQLTraceRecorder()
    let dbManager = try DatabaseManager(pool: makeTracedDatabasePool(in: root, recorder: recorder))
    let playlistID = try seedPerfDatabase(dbManager)

    let expectedOrder: [Int64] = try dbManager.dbQueue.read { db in
        try Int64.fetchAll(db, sql: "SELECT id FROM tracks ORDER BY id LIMIT 1200")
    }
    #expect(expectedOrder.count == 1200)

    for _ in 0..<5 {
        var tracks = dbManager.loadTracksForPlaylist(playlistID, populateArtwork: false)
        dbManager.populateAlbumArtworkThumbnailsForTracks(&tracks)
        #expect(tracks.count == 1200)
        #expect(tracks.compactMap(\.trackId) == expectedOrder)
        #expect(Set(tracks.compactMap(\.trackId)).count == 1200)
        #expect(tracks.allSatisfy { $0.albumArtworkThumbnail != nil })
    }

    try assertPlaylistOrderQueryPlan(dbManager, playlistID: playlistID, recorder: recorder)
}

private func assertPlaylistOrderQueryPlan(
    _ dbManager: DatabaseManager,
    playlistID: UUID,
    recorder: SQLTraceRecorder
) throws {
    let executedSQL = try #require(
        recorder.first { $0.contains("FROM playlist_tracks") && $0.contains("ORDER BY playlist_tracks.position") }
    )
    let plan = try dbManager.dbQueue.read { db in
        try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(executedSQL)", arguments: [playlistID.uuidString])
            .compactMap { $0["detail"] as? String }
    }
    #expect(plan.contains { $0.contains("idx_playlist_tracks_playlist_position") })
    #expect(!plan.contains { $0.contains("TEMP B-TREE FOR ORDER BY") })
    #expect(!plan.contains { $0 == "SCAN tracks" })
}

@Suite(.serialized)
struct QueryPlanAndSearchArtworkDefaultsTests {
    @Test func albumFilterItemsUsesCoveringIndexWithoutTableScanOrDistinctTempBTree() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-album-filter-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let dbManager = try DatabaseManager(pool: DatabaseFactory.makePool(at: root.appendingPathComponent("test.db")))
        try seedAlbumFilterFixture(in: dbManager)

        let key = "hideDuplicateTracks"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }

        UserDefaults.standard.set(true, forKey: key)
        let hiddenDupItems = dbManager.getAlbumFilterItems()
        #expect(hiddenDupItems.map(\.name) == ["Indexed Album", "Unknown Album"])
        #expect(hiddenDupItems.map(\.count) == [1, 1])

        try assertAlbumFilterQueryPlan(in: dbManager)
    }

    @Test func albumFilterQueryPlanRemainsIndexedUnderStaleStats() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-stale-stats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let dbManager = try DatabaseManager(pool: DatabaseFactory.makePool(at: root.appendingPathComponent("test.db")))
        try seedStaleStatsLibrary(in: dbManager)
        try assertAlbumFilterQueryPlan(in: dbManager)
    }

    @Test func playlistLoadPlanStaysIndexedAfterLibraryGrowthAndReopen() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-reopen-opt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let dbURL = root.appendingPathComponent("reopen.db")
        let playlistID = try seedOneTrackAndGrowWithoutAnalyze(at: dbURL)

        let reopened = try DatabaseManager(pool: DatabaseFactory.makePool(at: dbURL))
        let loaded = reopened.loadTracksForPlaylist(playlistID, populateArtwork: false)
        #expect(loaded.count == 1500)

        let recorder = SQLTraceRecorder()
        let traced = try DatabaseManager(pool: makeTracedDatabasePool(at: dbURL, recorder: recorder))
        _ = traced.loadTracksForPlaylist(playlistID, populateArtwork: false)
        try assertPlaylistOrderQueryPlan(reopened, playlistID: playlistID, recorder: recorder)
    }

    @Test func ftsSearchDefaultsToNoArtworkUnlessExplicitlyRequested() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-search-art-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let dbManager = try DatabaseManager(pool: DatabaseFactory.makePool(at: root.appendingPathComponent("test.db")))
        let artworkBytes = Data(repeating: 0xAA, count: 256)
        try seedSearchTrack(title: "Searchable Moonlight", artworkBytes: artworkBytes, in: dbManager)

        let ftsDefault = dbManager.searchTracksUsingFTS("Moonlight")
        #expect(ftsDefault.count == 1)
        #expect(ftsDefault.first?.albumArtworkData == nil)
        #expect(ftsDefault.first?.albumArtworkThumbnail == nil)

        let libraryDefault = LibrarySearch.searchTracks([], with: "Moonlight", databaseManager: dbManager)
        #expect(libraryDefault.count == 1)
        #expect(libraryDefault.first?.albumArtworkData == nil)

        let explicitArtwork = LibrarySearch.searchTracks([], with: "Moonlight", populateArtwork: true, databaseManager: dbManager)
        #expect(explicitArtwork.count == 1)
        #expect(explicitArtwork.first?.albumArtworkData == artworkBytes)
    }

    private func seedAlbumFilterFixture(in dbManager: DatabaseManager) throws {
        try dbManager.dbQueue.write { db in
            let folderId = try insertLibraryRootFolder(db)
            let album = Album(title: "Indexed Album")
            album.totalTracks = 1
            try album.insert(db)
            let albumId = try #require(album.id)

            for (index, duplicate) in [false, true].enumerated() {
                var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("track_\(index).mp3"))
                track.folderId = folderId
                track.title = "Song \(index)"
                track.artist = "Artist"
                track.album = "Indexed Album"
                track.albumId = albumId
                track.isDuplicate = duplicate
                try track.insert(db)
            }

            var unknown = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("unknown.mp3"))
            unknown.folderId = folderId
            unknown.title = "Loose Song"
            unknown.artist = "Artist"
            unknown.album = "Unknown Album"
            try unknown.insert(db)
            try db.execute(sql: "ANALYZE")
        }
    }

    private func seedOneTrackAndGrowWithoutAnalyze(at dbURL: URL) throws -> UUID {
        let playlist = Playlist(name: "Growth Playlist")
        do {
            let initial = try DatabaseManager(pool: DatabaseFactory.makePool(at: dbURL))
            try initial.dbQueue.write { db in
                let folderId = try insertLibraryRootFolder(db)
                try playlist.insert(db)
                let track = try insertTestTrack(db, file: "seed.mp3", title: "Seed", artist: "Artist")
                let trackId = try #require(track.trackId)
                try PlaylistTrack(playlistId: playlist.id.uuidString, trackId: trackId, position: 0, dateAdded: Date()).insert(db)
                try db.execute(sql: "ANALYZE")
                for idx in 1..<2000 {
                    var extra = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("grow_\(idx).mp3"))
                    extra.folderId = folderId
                    extra.title = "Grow \(idx)"
                    try extra.insert(db)
                    if idx < 1500 {
                        try PlaylistTrack(playlistId: playlist.id.uuidString, trackId: db.lastInsertedRowID, position: idx, dateAdded: Date()).insert(db)
                    }
                }
            }
        }
        return playlist.id
    }

    private func seedStaleStatsLibrary(in dbManager: DatabaseManager) throws {
        let folderId = try dbManager.dbQueue.write { db -> Int64 in
            let folderId = try insertLibraryRootFolder(db)
            let album = Album(title: "Initial Album")
            album.totalTracks = 1
            try album.insert(db)
            var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("init.mp3"))
            track.folderId = folderId
            track.title = "Init"
            track.artist = "Init"
            track.album = "Initial Album"
            track.albumId = album.id
            try track.insert(db)
            try db.execute(sql: "ANALYZE")
            return folderId
        }
        try insertBulkAlbumsAndTracksWithoutAnalyze(folderId: folderId, in: dbManager)
    }

    private func insertBulkAlbumsAndTracksWithoutAnalyze(folderId: Int64, in dbManager: DatabaseManager) throws {
        try dbManager.dbQueue.write { db in
            var albumIDs: [Int64] = []
            for idx in 0..<1000 {
                let album = Album(title: "Bulk Album \(idx)")
                album.totalTracks = 3
                try album.insert(db)
                albumIDs.append(try #require(album.id))
            }
            for idx in 0..<3000 {
                let albumIndex = idx % 1000
                var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("bulk_\(idx).mp3"))
                track.folderId = folderId
                track.title = "Bulk \(idx)"
                track.artist = "Bulk Artist"
                track.album = "Bulk Album \(albumIndex)"
                track.albumId = albumIDs[albumIndex]
                try track.insert(db)
            }
        }
    }

    private func assertAlbumFilterQueryPlan(in dbManager: DatabaseManager) throws {
        let sql = DatabaseManager.albumFilterItemsSQL(hideDuplicates: true)
        let plan = try dbManager.dbQueue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)")
                .compactMap { $0["detail"] as? String }
        }
        #expect(plan.contains { $0.contains("idx_tracks_album_id_duplicate") })
        #expect(plan.contains { $0.contains("idx_albums_listing") })
        #expect(!plan.contains { $0.contains("SCAN counts") || $0.contains("SCAN t") })
        #expect(!plan.contains { $0.contains("SCAN a\n") || $0 == "SCAN a" })
        #expect(!plan.contains { $0.contains("TEMP B-TREE FOR count(DISTINCT)") })
    }

    private func seedSearchTrack(title: String, artworkBytes: Data, in dbManager: DatabaseManager) throws {
        try dbManager.dbQueue.write { db in
            let folderId = try insertLibraryRootFolder(db)
            let album = Album(title: "Cover Album")
            album.artworkData = artworkBytes
            try album.insert(db)
            let albumId = try #require(album.id)

            var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("searchable.mp3"))
            track.folderId = folderId
            track.title = title
            track.artist = "Searchable Artist"
            track.album = "Cover Album"
            track.albumId = albumId
            try track.insert(db)
        }
    }
}

// MARK: - Seeding

private func seedPerfDatabase(_ dbManager: DatabaseManager) throws -> UUID {
    try dbManager.dbQueue.write { db in
        let thumbnail = Data((0..<10_000).map { _ in UInt8.random(in: 0...255) })
        let folder = Folder(url: LibraryPathStore.libraryRoot)
        try folder.insert(db)
        guard let folderId = try Int64.fetchOne(db, sql: "SELECT id FROM folders ORDER BY id LIMIT 1") else {
            throw TestSeedError.missingFolderID
        }

        let albumIDs = try insertPerfAlbums(count: 100, thumbnail: thumbnail, in: db)
        try insertPerfTracks(count: 1500, folderId: folderId, albumIDs: albumIDs, in: db)
        return try insertPerfPlaylist(trackLimit: 1200, in: db)
    }
}

private func insertPerfAlbums(count: Int, thumbnail: Data, in db: Database) throws -> [Int64] {
    var albumIDs: [Int64] = []
    for albumIndex in 0..<count {
        let album = Album(title: "Perf Album \(albumIndex)")
        album.artworkThumbnail = thumbnail
        try album.insert(db)
        guard let albumId = album.id else { throw TestSeedError.missingAlbumID }
        albumIDs.append(albumId)
    }
    return albumIDs
}

private func insertPerfTracks(count: Int, folderId: Int64, albumIDs: [Int64], in db: Database) throws {
    for trackIndex in 0..<count {
        let albumIndex = trackIndex / 15
        let relativePath = "Music/Perf Album \(albumIndex)/\(String(format: "%04d", trackIndex)).mp3"
        let url = LibraryPathStore.libraryRoot.appendingPathComponent(relativePath)
        var track = FullTrack(url: url)
        track.folderId = folderId
        track.title = "Track \(trackIndex)"
        track.artist = "Artist \(albumIndex)"
        track.album = "Perf Album \(albumIndex)"
        track.albumId = albumIDs[albumIndex]
        try track.insert(db)
    }
}

private func insertPerfPlaylist(trackLimit: Int, in db: Database) throws -> UUID {
    let playlist = Playlist(name: "Perf Big Playlist")
    try playlist.insert(db)

    let trackIds: [Int64] = try Int64.fetchAll(db, sql: "SELECT id FROM tracks ORDER BY id LIMIT ?", arguments: [trackLimit])
    let now = Date()
    let rows: [PlaylistTrack] = trackIds.enumerated().map { position, trackId in
        PlaylistTrack(
            playlistId: playlist.id.uuidString,
            trackId: trackId,
            position: position,
            dateAdded: now.addingTimeInterval(TimeInterval(position))
        )
    }
    try PlaylistTrack.insertMany(rows, db: db)
    return playlist.id
}

private final class SQLTraceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var statements: [String] = []

    func record(_ sql: String) {
        lock.lock()
        statements.append(sql)
        lock.unlock()
    }

    func first(matching predicate: (String) -> Bool) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return statements.first(where: predicate)
    }
}

private func makeTracedDatabasePool(at url: URL? = nil, in directory: URL? = nil, recorder: SQLTraceRecorder) throws -> DatabasePool {
    var config = Configuration()
    config.prepareDatabase { db in
        db.trace { event in
            if case .statement(let statement) = event {
                recorder.record(statement.sql)
            }
        }
    }
    let path = url?.path ?? (directory ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("test-\(UUID().uuidString).db").path
    return try DatabasePool(path: path, configuration: config)
}

private enum TestSeedError: Error {
    case missingFolderID
    case missingAlbumID
}
