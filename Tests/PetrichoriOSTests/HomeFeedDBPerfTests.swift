import Foundation
import GRDB
import Testing
@testable import Petrichor

@MainActor
@Suite(.serialized)
struct HomeFeedDBPerfTests {
    nonisolated private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated private static let sampleThumb = Data(repeating: 0xAB, count: 64)
    nonisolated private static let fallbackThumb = Data(repeating: 0xCD, count: 48)

    private struct SeedFixture {
        let library: LibraryManager
        let database: DatabaseManager
        let directory: URL
        let smartFavorites: Playlist
        let bigPlaylist: Playlist
    }

    @Test func homeFeedUsesAlbumThumbnailAndTrackArtworkFallback() throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)

        try database.dbQueue.write { db in
            try seedAlbumPair(db: db, database: database)
        }

        let result = library.homeFeedAlbumsAndArtists(excludingFromHeavy: [], trackCountsByAlbumID: [:], now: Self.now)
        let byName = Dictionary(uniqueKeysWithValues: result.heavyRotation.map { ($0.name, $0) })
        #expect(byName["Album With Thumb"]?.artworkThumbnail == Self.sampleThumb)
        #expect(byName["Album Track Fallback"]?.artworkThumbnail == Self.fallbackThumb)
        #expect(byName["Album With Thumb"]?.trackCount == 1)
    }

    @Test func batchedArtistThumbnailsRespectRemoteFetchSetting() throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = "artistInfoFetchEnabled"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }

        try database.dbQueue.write { db in
            try insertArtist(name: "Fetched Artist", source: "deezer", thumb: Self.sampleThumb, in: db)
            try insertArtist(name: "Local Artist", source: nil, thumb: Self.fallbackThumb, in: db)
        }

        UserDefaults.standard.set(true, forKey: key)
        let remoteOnly = database.getArtistArtworkThumbnails(names: ["Fetched Artist", "Local Artist", "Missing"])
        #expect(remoteOnly["Fetched Artist"] == Self.sampleThumb)
        #expect(remoteOnly["Local Artist"] == nil)

        UserDefaults.standard.set(false, forKey: key)
        let allThumbs = database.getArtistArtworkThumbnails(names: ["Fetched Artist", "Local Artist"])
        #expect(allThumbs["Fetched Artist"] == Self.sampleThumb)
        #expect(allThumbs["Local Artist"] == Self.fallbackThumb)
    }

    @Test func smartPlaylistPreviewRespectsLimitAndPerfOn1500Tracks() throws {
        let fixture = try makeSeeded1500Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let homeResult = fixture.library.homeFeedAlbumsAndArtists(
            excludingFromHeavy: [], trackCountsByAlbumID: [:], now: Self.now
        )
        #expect(homeResult.heavyRotation.count == 10)
        #expect(homeResult.recentlyAdded.count == 10)
        #expect(homeResult.artists.count == 10)

        let preview = fixture.database.getPlaylistPreviewTracks(fixture.smartFavorites, limit: 4)
        #expect(preview.count == 4)
        #expect(preview.allSatisfy { $0.albumArtworkThumbnail != nil })
        #expect(fixture.library.recentlyPlayedAlbums(albumLimit: 10, trackCountsByAlbumID: [:]).count == 10)

        let timings = measureTimings(fixture: fixture)
        #expect(timings.home < 500)
        #expect(timings.preview < 200)
        #expect(timings.recent < 200)
        #expect(timings.load < 500)
    }

    // MARK: - Helpers

    private struct PerfTimings {
        let home: Double
        let preview: Double
        let recent: Double
        let load: Double
    }

    private func measureTimings(fixture: SeedFixture) -> PerfTimings {
        let home = medianMs(runs: 7) {
            _ = fixture.library.homeFeedAlbumsAndArtists(excludingFromHeavy: [], trackCountsByAlbumID: [:], now: Self.now)
        }
        let preview = medianMs(runs: 7) {
            _ = fixture.database.getPlaylistPreviewTracks(fixture.smartFavorites, limit: 4)
        }
        let recent = medianMs(runs: 7) {
            _ = fixture.library.recentlyPlayedAlbums(albumLimit: 10, trackCountsByAlbumID: [:])
        }
        let load = medianMs(runs: 5) {
            _ = fixture.database.loadTracksForPlaylist(fixture.bigPlaylist.id, populateArtwork: false)
        }
        return PerfTimings(home: home, preview: preview, recent: recent, load: load)
    }

    nonisolated private func seedAlbumPair(db: Database, database: DatabaseManager) throws {
        var first = try insertTestTrack(
            db, file: "t1.mp3", title: "T1", artist: "Artist A", album: "Album With Thumb", playCount: 8
        )
        first.lastPlayedDate = Self.now
        try database.processTrackAlbum(&first, in: db)
        try first.update(db)
        try db.execute(
            sql: "UPDATE albums SET artwork_thumbnail = ? WHERE id = ?",
            arguments: [Self.sampleThumb, first.albumId]
        )

        var second = try insertTestTrack(
            db, file: "t2.mp3", title: "T2", artist: "Artist B", album: "Album Track Fallback", playCount: 6
        )
        second.lastPlayedDate = Self.now
        second.trackArtworkData = Self.fallbackThumb
        try database.processTrackAlbum(&second, in: db)
        try second.update(db)
    }

    nonisolated private func insertArtist(name: String, source: String?, thumb: Data, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO artists (
                    name, normalized_name, sort_name, total_tracks, artwork_thumbnail, image_source, created_at, updated_at
                ) VALUES (?, ?, ?, 1, ?, ?, ?, ?)
                """,
            arguments: [name, name.lowercased(), name.lowercased(), thumb, source, Self.now, Self.now]
        )
    }

    private func makeSeeded1500Fixture() throws -> SeedFixture {
        let (database, directory) = try makeTestDatabaseManager()
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let (smart, big) = try database.dbQueue.write { db -> (Playlist, Playlist) in
            let folderId = try insertLibraryRootFolder(db)
            let artistIds = try seed50Artists(in: db)
            let albumIds = try seed100Albums(in: db)
            let trackIds = try seed1500Tracks(folderId: folderId, artistIds: artistIds, albumIds: albumIds, in: db)
            return try seedPlaylists(trackIds: trackIds, in: db)
        }
        return SeedFixture(library: library, database: database, directory: directory, smartFavorites: smart, bigPlaylist: big)
    }

    nonisolated private func seed50Artists(in db: Database) throws -> [Int64] {
        let thumb = Data(repeating: 0x11, count: 6_000)
        var ids: [Int64] = []
        for idx in 0..<50 {
            let name = String(format: "Artist %02d", idx)
            try db.execute(
                sql: """
                    INSERT INTO artists (
                        name, normalized_name, sort_name, total_tracks, artwork_thumbnail, image_source, created_at, updated_at
                    ) VALUES (?, ?, ?, 30, ?, 'deezer', ?, ?)
                    """,
                arguments: [name, name.lowercased(), name.lowercased(), thumb, Self.now, Self.now]
            )
            ids.append(db.lastInsertedRowID)
        }
        return ids
    }

    nonisolated private func seed100Albums(in db: Database) throws -> [Int64] {
        let thumb = Data(repeating: 0x22, count: 8_000)
        let full = Data(repeating: 0x33, count: 35_000)
        var ids: [Int64] = []
        for idx in 0..<100 {
            let title = String(format: "Album %03d", idx)
            try db.execute(
                sql: """
                    INSERT INTO albums (
                        title, normalized_title, sort_title, release_year, total_tracks,
                        artwork_thumbnail, artwork_data, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, 15, ?, ?, ?, ?)
                    """,
                arguments: [title, title.lowercased(), title.lowercased(), 2000 + (idx % 25), thumb, full, Self.now, Self.now]
            )
            ids.append(db.lastInsertedRowID)
        }
        return ids
    }

    nonisolated private func seed1500Tracks(
        folderId: Int64,
        artistIds: [Int64],
        albumIds: [Int64],
        in db: Database
    ) throws -> [Int64] {
        var ids: [Int64] = []
        ids.reserveCapacity(1_500)
        for idx in 0..<1_500 {
            let trackId = try insertSeedTrack(idx: idx, folderId: folderId, albumIds: albumIds, in: db)
            ids.append(trackId)
            try TrackArtist(trackId: trackId, artistId: artistIds[(idx % 100) % 50], position: 0).insert(db)
        }
        return ids
    }

    nonisolated private func insertSeedTrack(idx: Int, folderId: Int64, albumIds: [Int64], in db: Database) throws -> Int64 {
        let albumIdx = idx % 100
        let artistName = String(format: "Artist %02d", albumIdx % 50)
        var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("track_\(idx).flac"))
        track.folderId = folderId
        track.title = "Track \(idx)"
        track.artist = artistName
        track.album = String(format: "Album %03d", albumIdx)
        track.albumArtist = artistName
        track.genre = "Rock"
        track.year = "2024"
        track.duration = 210
        track.playCount = idx < 300 ? (idx % 12) + 1 : 0
        track.lastPlayedDate = idx < 200 ? Self.now.addingTimeInterval(-Double(idx) * 3_600) : nil
        track.dateAdded = Self.now.addingTimeInterval(-Double(idx) * 86_400)
        track.isFavorite = idx.isMultiple(of: 5)
        track.albumId = albumIds[albumIdx]
        try track.insert(db)
        return db.lastInsertedRowID
    }

    nonisolated private func seedPlaylists(trackIds: [Int64], in db: Database) throws -> (Playlist, Playlist) {
        let criteria = SmartPlaylistCriteria(
            rules: [SmartPlaylistCriteria.Rule(field: "isFavorite", condition: .equals, value: "true")],
            sortBy: "title",
            sortAscending: true
        )
        let smart = Playlist(name: "Favorites", criteria: criteria, isUserEditable: false)
        try smart.insert(db)

        let big = Playlist(name: "Big 1200", tracks: [])
        try big.insert(db)
        for (pos, trackId) in trackIds.prefix(1_200).enumerated() {
            try db.execute(
                sql: "INSERT INTO playlist_tracks (playlist_id, track_id, position, date_added) VALUES (?, ?, ?, ?)",
                arguments: [big.id.uuidString, trackId, pos, Self.now]
            )
        }
        return (smart, big)
    }

    nonisolated private func medianMs(runs: Int, _ body: () -> Void) -> Double {
        var samples: [Double] = []
        samples.reserveCapacity(runs)
        for _ in 0..<runs {
            let start = CFAbsoluteTimeGetCurrent()
            body()
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
        }
        samples.sort()
        return samples[samples.count / 2]
    }
}
