import CoreGraphics
import Foundation
import GRDB
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import Petrichor

/// `runPendingBackgroundMigrations` finishes, after launch, the one-time jobs
/// that schema migrations v8–v16 queue: artwork recompression, the artist
/// association rebuild, the album-artist backfill, thumbnails and the
/// artwork column move. A fresh `DatabaseManager` has all of them pending,
/// which is the state an upgraded library is in on first launch.
@Suite(.serialized)
struct BackgroundMigrationTests {
    @Test func anEmptyLibraryCompletesEveryJobAndStillMovesArtworkLast() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await manager.runPendingBackgroundMigrations() == false)

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            #expect(try db.columns(in: "albums").map(\.name).suffix(2) == ["artwork_thumbnail", "artwork_data"])
            #expect(try db.columns(in: "artists").map(\.name).suffix(2) == ["artwork_thumbnail", "artwork_data"])
            #expect(try db.columns(in: "tracks").map(\.name).last == "track_artwork_data")
        }
        #expect(await manager.runPendingBackgroundMigrations() == false)
    }

    @Test func anUpgradedLibraryIsRebuiltWithoutLosingItsData() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let artwork = makeTestImage(width: 1200, height: 1200)

        // A library from before v9: albums and tracks exist, the junction rows
        // are whatever an older parser left (here: none), and artwork has no
        // thumbnail yet.
        try await manager.dbQueue.write { db throws in
            let album = Album(title: "Views")
            album.artworkData = artwork
            try album.insert(db)
            let artist = Artist(name: "Кино")
            artist.artworkData = artwork
            try artist.insert(db)
            try insertTestTrack(db, file: "Drake - One Dance.mp3", title: "One Dance",
                                artist: "Drake feat. Wizkid & Kyla", album: "Views", playCount: 7, albumId: album.id)
            try insertTestTrack(db, file: "Drake - One Dance (copy).mp3", title: "One Dance",
                                artist: "Drake feat. Wizkid & Kyla", album: "Views", isDuplicate: true, albumId: album.id)
            try insertTestTrack(db, file: "Кино - Группа крови.mp3", title: "Группа крови",
                                artist: "Кино", albumArtist: "Виктор Цой", composer: "Виктор Цой", playCount: 3)
            try db.execute(
                sql: """
                    INSERT INTO playlists (id, name, type, is_user_editable, is_content_editable, date_created, date_modified)
                    VALUES ('mix', 'Mix', 'regular', 1, 1, ?, ?)
                    """,
                arguments: [Date(), Date()]
            )
            try db.execute(sql: "INSERT INTO playlist_tracks (playlist_id, track_id, position, date_added) SELECT 'mix', id, id, ? FROM tracks",
                           arguments: [Date()])
        }
        let tracksBefore = try await manager.dbQueue.read { try trackRows($0) }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            #expect(try trackRows(db) == tracksBefore)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist_tracks") == 3)

            // v9: associations come from the current parser, in tag order.
            let oneDance = try #require(try Int64.fetchOne(db, sql: "SELECT id FROM tracks WHERE title = 'One Dance' AND is_duplicate = 0"))
            #expect(try linkedArtistNames(trackId: oneDance, role: TrackArtist.Role.artist, in: db) == ["Drake", "Wizkid", "Kyla"])
            let blood = try #require(try Int64.fetchOne(db, sql: "SELECT id FROM tracks WHERE title = 'Группа крови'"))
            #expect(try linkedArtistNames(trackId: blood, role: TrackArtist.Role.composer, in: db) == ["Виктор Цой"])
            #expect(try linkedArtistNames(trackId: blood, role: TrackArtist.Role.albumArtist, in: db) == ["Виктор Цой"])

            // v12: a track without an album-artist tag still has one, from its artist.
            let duplicate = try #require(try Int64.fetchOne(db, sql: "SELECT id FROM tracks WHERE is_duplicate = 1"))
            #expect(try linkedArtistNames(trackId: duplicate, role: TrackArtist.Role.albumArtist, in: db) == ["Drake", "Wizkid", "Kyla"])

            // The album the tracks point at keeps its row, artwork and artists.
            let albumId = try #require(try Int64.fetchOne(db, sql: "SELECT album_id FROM tracks WHERE id = ?", arguments: [oneDance]))
            #expect(try Album.fetchCount(db) == 1)
            #expect(try albumArtistRows(albumId: albumId, in: db).first == "primary:Drake")
            #expect(try Int.fetchOne(db, sql: "SELECT total_tracks FROM albums WHERE id = ?", arguments: [albumId]) == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT total_tracks FROM artists WHERE name = 'Drake'") == 1)

            // v8, v13, v16: artwork stays, thumbnails are JPEG, BLOBs are last.
            let albumArtwork = try #require(try Row.fetchOne(db, sql: "SELECT artwork_data, artwork_thumbnail FROM albums"))
            #expect((albumArtwork["artwork_data"] as Data?) != nil)
            let thumbnail = try #require(albumArtwork["artwork_thumbnail"] as Data?)
            #expect(ImageUtils.isJPEG(thumbnail))
            let artistThumbnail = try Data.fetchOne(db, sql: "SELECT artwork_thumbnail FROM artists WHERE name = 'Кино'")
            #expect(artistThumbnail.map(ImageUtils.isJPEG) == true)
            #expect(try db.columns(in: "albums").map(\.name).suffix(2) == ["artwork_thumbnail", "artwork_data"])
            #expect(try db.columns(in: "tracks").map(\.name).last == "track_artwork_data")

            // The table rebuild kept the search index and its triggers.
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'крови'") == 1)
        }

        _ = try await manager.dbQueue.write { db throws in
            try insertTestTrack(db, file: "Земфира - Хочешь.mp3", title: "Хочешь", artist: "Земфира")
        }
        let found = try await manager.dbQueue.read { db throws in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'Хочешь'")
        }
        #expect(found == 1)
    }

    /// A rebuild interrupted after some batches resumes from the saved offset
    /// and keeps what the finished batches wrote.
    @Test func anInterruptedArtistRebuildResumesWithoutClearingFinishedBatches() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await manager.dbQueue.write { db throws in
            let first = try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино & Земфира")
            try manager.processTrackArtists(first, in: db)
            try insertTestTrack(db, file: "b.mp3", title: "B", artist: "Сплин feat. Би-2")
            try db.execute(sql: "UPDATE background_migrations SET completed_at = ? WHERE identifier != 'v9_background_rebuild_artist_associations'",
                           arguments: [Date()])
            try db.execute(sql: #"UPDATE background_migrations SET progress = '{"offset":1}' WHERE completed_at IS NULL"#)
        }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            let ids = try Int64.fetchAll(db, sql: "SELECT id FROM tracks ORDER BY id")
            #expect(try linkedArtistNames(trackId: ids[0], role: TrackArtist.Role.artist, in: db) == ["Кино", "Земфира"])
            #expect(try linkedArtistNames(trackId: ids[1], role: TrackArtist.Role.artist, in: db) == ["Сплин", "Би-2"])
        }
    }

    @Test func aFailedJobStaysPendingAndAnUnknownJobIsSkipped() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await manager.dbQueue.write { db throws in
            try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино")
            try db.execute(sql: "UPDATE background_migrations SET completed_at = ?", arguments: [Date()])
            try db.execute(sql: "INSERT INTO background_migrations (identifier, resumable) VALUES ('v99_from_a_newer_build', 1)")
        }

        #expect(await manager.runPendingBackgroundMigrations())
        // A job this build does not know is left for the build that queued it.
        #expect(try await manager.dbQueue.read { try pendingJobs($0) } == ["v99_from_a_newer_build"])
    }

    /// v8 resumed at `tracks` leaves the album and artist artwork it already
    /// passed untouched and recompresses the tables after the saved one.
    @Test func anInterruptedArtworkRecompressionResumesAtTheSavedTable() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let noisy = makeNoiseImage(side: 900)
        try await manager.dbQueue.write { db throws in
            let album = Album(title: "Views")
            album.artworkData = noisy
            try album.insert(db)
            try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино")
            try db.execute(sql: "UPDATE tracks SET track_artwork_data = ?", arguments: [noisy])
            try leaveOnlyJob("v8_background_convert_artwork_to_heic", progress: #"{"table":"tracks","offset":0}"#, in: db)
        }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            #expect(try Data.fetchOne(db, sql: "SELECT artwork_data FROM albums") == noisy)
            let trackArtwork = try #require(try Data.fetchOne(db, sql: "SELECT track_artwork_data FROM tracks"))
            #expect(trackArtwork.count < noisy.count)
        }
    }

    /// v13 resumed at `artists` leaves albums without thumbnails.
    @Test func anInterruptedThumbnailBackfillResumesAtTheSavedTable() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let artwork = makeTestImage(width: 600, height: 600)
        try await manager.dbQueue.write { db throws in
            let album = Album(title: "Views")
            album.artworkData = artwork
            try album.insert(db)
            let artist = Artist(name: "Кино")
            artist.artworkData = artwork
            try artist.insert(db)
            try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино")
            try leaveOnlyJob("v13_background_fill_artwork_thumbnail", progress: #"{"table":"artists","offset":0}"#, in: db)
        }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            #expect(try Data.fetchOne(db, sql: "SELECT artwork_thumbnail FROM albums") == nil)
            #expect(try Data.fetchOne(db, sql: "SELECT artwork_thumbnail FROM artists") != nil)
        }
    }

    /// v16 resumed at `artists` past the first id re-encodes only the rows after it.
    @Test func anInterruptedJPEGConversionResumesAfterTheSavedRow() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = makeTestImage(width: 200, height: 200)
        try await manager.dbQueue.write { db throws in
            for name in ["Views", "Ghosts"] {
                let album = Album(title: name)
                album.artworkThumbnail = png
                try album.insert(db)
            }
            for name in ["Кино", "Земфира"] {
                let artist = Artist(name: name)
                artist.artworkThumbnail = png
                try artist.insert(db)
            }
            try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино")
            let firstArtist = try Int64.fetchOne(db, sql: "SELECT MIN(id) FROM artists") ?? 0
            try leaveOnlyJob("v16_background_jpeg_thumbnails", progress: #"{"table":"artists","lastID":\#(firstArtist)}"#, in: db)
        }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            let albums = try Data.fetchAll(db, sql: "SELECT artwork_thumbnail FROM albums ORDER BY id")
            #expect(albums.map(ImageUtils.isJPEG) == [false, false])
            let artists = try Data.fetchAll(db, sql: "SELECT artwork_thumbnail FROM artists ORDER BY id")
            #expect(artists.map(ImageUtils.isJPEG) == [false, true])
        }
    }

    /// v12 resumed at offset 1 links only the tracks after the saved offset.
    @Test func anInterruptedAlbumArtistBackfillResumesAtTheSavedOffset() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await manager.dbQueue.write { db throws in
            try insertTestTrack(db, file: "a.mp3", title: "A", artist: "Кино")
            try insertTestTrack(db, file: "b.mp3", title: "B", artist: "Земфира")
            try leaveOnlyJob("v12_background_backfill_album_artists", progress: #"{"offset":1}"#, in: db)
        }

        #expect(await manager.runPendingBackgroundMigrations())

        try await manager.dbQueue.read { db throws in
            #expect(try pendingJobs(db).isEmpty)
            let ids = try Int64.fetchAll(db, sql: "SELECT id FROM tracks ORDER BY id")
            #expect(try linkedArtistNames(trackId: ids[0], role: TrackArtist.Role.albumArtist, in: db).isEmpty)
            #expect(try linkedArtistNames(trackId: ids[1], role: TrackArtist.Role.albumArtist, in: db) == ["Земфира"])
        }
    }
}

// MARK: - Helpers

/// Completes every queued job but `identifier`, which keeps `progress` as an
/// interrupted run would have saved it.
private func leaveOnlyJob(_ identifier: String, progress: String, in db: Database) throws {
    try db.execute(sql: "UPDATE background_migrations SET completed_at = ? WHERE identifier != ?", arguments: [Date(), identifier])
    try db.execute(sql: "UPDATE background_migrations SET progress = ? WHERE identifier = ?", arguments: [progress, identifier])
}

/// A PNG of seeded noise: large as PNG, so recompression always shrinks it.
private func makeNoiseImage(side: Int) -> Data {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    var pixels = [UInt8](repeating: 255, count: side * side * 4)
    for index in pixels.indices where index % 4 != 3 {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        pixels[index] = UInt8(truncatingIfNeeded: state >> 56)
    }
    let context = CGContext(
        data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func pendingJobs(_ db: Database) throws -> [String] {
    try String.fetchAll(db, sql: "SELECT identifier FROM background_migrations WHERE completed_at IS NULL ORDER BY identifier")
}

private func trackRows(_ db: Database) throws -> [String] {
    try String.fetchAll(db, sql: """
        SELECT id || '|' || path || '|' || title || '|' || artist || '|' || IFNULL(album_id, '') || '|' ||
               play_count || '|' || is_duplicate
        FROM tracks ORDER BY id
        """)
}
