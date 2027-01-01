import Foundation
import GRDB
import Testing
@testable import Petrichor

/// `DatabaseMigrator` carries every installed library from the schema it was
/// created with to the current one. Each case builds the database an older
/// build left on disk, then runs the remaining migrations one at a time and
/// checks that the library's rows survive every step.
@Suite
struct DatabaseMigrationTests {
    private static let v21DroppedIndexes: Set<String> = [
        "idx_tracks_rating",
        "idx_tracks_compilation",
        "idx_tracks_media_type",
        "idx_tracks_album_id",
        "idx_tracks_album",
        "idx_playlist_tracks_playlist_id",
        "idx_track_artists_track_id",
        "idx_album_artists_album_id",
        "idx_albums_normalized_title"
    ]

    private static let pendingBackgroundJobs: Set<String> = [
        "v8_background_convert_artwork_to_heic",
        "v9_background_rebuild_artist_associations",
        "v12_background_backfill_album_artists",
        "v13_background_fill_artwork_thumbnail",
        "v16_background_jpeg_thumbnails",
        "v16_background_move_artwork_columns_last"
    ]

    // MARK: - Step by step from v1

    @Test func everyStepFromTheFirstSchemaKeepsTheLibrary() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = try makeTestDatabasePool(in: root)
        let migrator = DatabaseMigrator.setupMigrator()
        let identifiers = migrator.migrations
        #expect(identifiers.first == "v1_initial_schema")

        try migrator.migrate(pool, upTo: "v1_initial_schema")
        let favoritedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try pool.write { db in try insertFirstSchemaLibrary(db, dateAdded: favoritedAt) }
        let before = try pool.read(LibrarySnapshot.init)

        for identifier in identifiers.dropFirst() {
            try migrator.migrate(pool, upTo: identifier)
            let after = try pool.read(LibrarySnapshot.init)
            #expect(after == before, "rows changed by \(identifier)")
        }

        try pool.read { db throws in
            #expect(try migrator.appliedIdentifiers(db) == Set(identifiers))
            try assertMigratedColumnsAndCounts(in: db, favoritedAt: favoritedAt)
            try assertMigratedPlaylistsAndJobs(in: db)
            try assertMigratedTablesAndIndexes(in: db)
        }

        // The migrated file is usable through the app's own types.
        let manager = try DatabaseManager(pool: pool)
        let tracks = try manager.dbQueue.read { try Track.fetchAll($0) }
        #expect(Set(tracks.map(\.title)) == ["Above Your Hand", "Above Your Hand", "Группа крови"])
        try manager.dbQueue.write { db throws in
            try db.execute(sql: "UPDATE tracks SET title = 'Звезда по имени Солнце' WHERE title = 'Группа крови'")
        }
        try manager.dbQueue.read { db throws in
            #expect(try searchCount("Солнце", in: db) == 1)
            #expect(try searchCount("Группа", in: db) == 0)
        }
    }

    // MARK: - Fresh and reopened databases

    @Test func aFreshDatabaseReachesTheLatestSchemaAndReopensWithoutWork() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = try makeTestDatabasePool(in: root)

        _ = try DatabaseManager(pool: pool)
        let migrator = DatabaseMigrator.setupMigrator()
        let schemaAfterFirstOpen = try pool.read(SchemaSnapshot.init)
        try pool.read { db throws in
            #expect(try migrator.hasCompletedMigrations(db))
            #expect(try Playlist.fetchCount(db) == BuiltInPlaylist.allCases.map { $0.makePlaylist() }.count)
            #expect(try String.fetchSet(db, sql: "SELECT identifier FROM background_migrations") == Self.pendingBackgroundJobs)
        }

        // Reopening runs no migration again: no second seed, no duplicate job rows.
        _ = try DatabaseManager(pool: pool)
        #expect(try pool.read(SchemaSnapshot.init) == schemaAfterFirstOpen)
        try pool.read { db throws in
            #expect(try Playlist.fetchCount(db) == BuiltInPlaylist.allCases.map { $0.makePlaylist() }.count)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM background_migrations") == Self.pendingBackgroundJobs.count)
        }
    }

    /// Libraries created before the app adopted `DatabaseMigrator` have the
    /// tables but no `grdb_migrations` record; v1 must adopt them as-is.
    @Test func aDatabaseFromBeforeTheMigratorIsAdoptedAsTheBaseline() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = try makeTestDatabasePool(in: root)
        try pool.write { db throws in
            try DatabaseManager.setupDatabaseSchema(in: db)
            try db.execute(sql: "CREATE TABLE pinned_items (id INTEGER PRIMARY KEY, item_type TEXT)")
            try db.execute(sql: "INSERT INTO pinned_items (item_type) VALUES ('artist')")
            try insertFirstSchemaLibrary(db, dateAdded: Date(timeIntervalSince1970: 1_700_000_000))
        }
        let before = try pool.read(LibrarySnapshot.init)

        _ = try DatabaseManager(pool: pool)

        #expect(try pool.read(LibrarySnapshot.init) == before)
        try pool.read { db throws in
            #expect(try DatabaseMigrator.setupMigrator().hasCompletedMigrations(db))
            #expect(try !db.tableExists("pinned_items"))
            // Seeding is v1's fresh-database branch only; the existing playlists stay as they were.
            #expect(try Playlist.fetchCount(db) == BuiltInPlaylist.allCases.map { $0.makePlaylist() }.count + 1)
        }
    }

    @Test func v21DropsPreexistingRedundantIndexesAndPopulatesStats() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pool = try makeTestDatabasePool(in: root)
        let migrator = DatabaseMigrator.setupMigrator()
        try migrator.migrate(pool, upTo: "v20_discover_exposure")

        try pool.write { db throws in
            try insertFirstSchemaLibrary(db, dateAdded: Date(timeIntervalSince1970: 1_700_000_000))
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tracks_rating ON tracks(rating);
                CREATE INDEX IF NOT EXISTS idx_tracks_compilation ON tracks(compilation);
                CREATE INDEX IF NOT EXISTS idx_tracks_media_type ON tracks(media_type);
                CREATE INDEX IF NOT EXISTS idx_tracks_primary_track_id ON tracks(primary_track_id);
                CREATE INDEX IF NOT EXISTS idx_tracks_duplicate_group_id ON tracks(duplicate_group_id);
                CREATE INDEX IF NOT EXISTS idx_tracks_album_id ON tracks(album_id);
                CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album);
                CREATE INDEX IF NOT EXISTS idx_playlist_tracks_playlist_id ON playlist_tracks(playlist_id);
                CREATE INDEX IF NOT EXISTS idx_track_artists_track_id ON track_artists(track_id);
                CREATE INDEX IF NOT EXISTS idx_album_artists_album_id ON album_artists(album_id);
                CREATE INDEX IF NOT EXISTS idx_albums_normalized_title ON albums(normalized_title);
                DROP INDEX IF EXISTS idx_playlist_tracks_playlist_position;
                """)
        }

        try migrator.migrate(pool, upTo: "v21_index_cleanup_and_analyze")

        try pool.read { db throws in
            let allIndexes = try Set(
                ["albums", "artists", "tracks", "playlist_tracks", "track_artists", "album_artists"]
                    .flatMap { try db.indexes(on: $0).map(\.name) }
            )
            #expect(allIndexes.isDisjoint(with: Self.v21DroppedIndexes))
            let playlistPositionIndex = try db.indexes(on: "playlist_tracks")
                .first { $0.name == "idx_playlist_tracks_playlist_position" }
            #expect(playlistPositionIndex?.columns == ["playlist_id", "position", "track_id"])

            let analyzedTables = try String.fetchSet(db, sql: "SELECT DISTINCT tbl FROM sqlite_stat1")
            #expect(analyzedTables.isSuperset(of: ["tracks", "albums", "artists", "playlist_tracks"]))
            #expect(allIndexes.contains("idx_tracks_primary_track_id"))
            #expect(allIndexes.contains("idx_tracks_duplicate_group_id"))
            try assertV21QueryPlans(in: db)
        }
    }

    private func assertV21QueryPlans(in db: Database) throws {
        let deletePlan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN DELETE FROM tracks WHERE id = 1")
            .compactMap { $0["detail"] as? String }
        #expect(deletePlan.contains { $0.contains("idx_tracks_primary_track_id") })
        #expect(!deletePlan.contains { $0 == "SCAN tracks" })
        let dupSQL = "EXPLAIN QUERY PLAN SELECT COUNT(DISTINCT duplicate_group_id) "
            + "FROM tracks WHERE duplicate_group_id IS NOT NULL"
        let dupPlan = try Row.fetchAll(db, sql: dupSQL)
            .compactMap { $0["detail"] as? String }
        #expect(dupPlan.contains { $0.contains("idx_tracks_duplicate_group_id") })
        #expect(!dupPlan.contains { $0 == "SCAN tracks" })
    }

    @Test func databaseFactoryConfiguresPerformancePragmasAndAllowsReaders() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("factory.db")
        let pool = try DatabaseFactory.makePool(at: dbURL)
        _ = try DatabaseManager(pool: pool)

        try pool.read { db throws in
            #expect(try Int.fetchOne(db, sql: "PRAGMA cache_size") == -16384)
            #expect(try Int.fetchOne(db, sql: "PRAGMA temp_store") == 2)
            #expect(try Int.fetchOne(db, sql: "PRAGMA busy_timeout") == 5000)
            let mmapSize = try #require(try Int.fetchOne(db, sql: "PRAGMA mmap_size"))
            #if os(macOS)
            #expect(mmapSize == 33_554_432)
            #else
            // iOS SQLite builds may clamp SQLITE_MAX_MMAP_SIZE below 32 MiB.
            #expect((0...33_554_432).contains(mmapSize))
            #endif
        }
    }

    private func assertMigratedColumnsAndCounts(in db: Database, favoritedAt: Date) throws {
        #expect(try db.columns(in: "folders").contains { $0.name == "shasum_hash" })
        #expect(try db.columns(in: "tracks").contains { $0.name == "lossless" })
        let favorited = try Date.fetchOne(db, sql: "SELECT date_favorited FROM tracks WHERE title = 'Above Your Hand'")
        #expect(favorited == favoritedAt)
        let notFavorited = try Row.fetchOne(db, sql: "SELECT date_favorited FROM tracks WHERE title = 'Группа крови'")
        #expect(notFavorited != nil)
        #expect((notFavorited?["date_favorited"] as Date?) == nil)
        #expect(try Int.fetchOne(db, sql: "SELECT total_tracks FROM artists WHERE name = 'Annabel'") == 1)
        #expect(try searchCount("Группа", in: db) == 1)
        #expect(try searchCount("Annabel", in: db) == 2)
    }

    private func assertMigratedPlaylistsAndJobs(in db: Database) throws {
        let mostPlayed = try String.fetchOne(
            db, sql: "SELECT smart_criteria FROM playlists WHERE name = ?", arguments: [BuiltInPlaylist.mostPlayed.rawValue]
        )
        #expect(mostPlayed?.contains(#""condition":"greaterThanOrEqual""#) == true)
        #expect(mostPlayed?.contains(#""condition":"greaterThan""#) == false)
        let favorites = try Playlist.filter(Playlist.Columns.name == BuiltInPlaylist.favorites.rawValue).fetchOne(db)
        #expect(favorites?.smartCriteria?.sortBy == "dateFavorited")
        #expect(favorites?.smartCriteria?.sortAscending == false)

        let pending = try String.fetchSet(db, sql: "SELECT identifier FROM background_migrations WHERE completed_at IS NULL")
        #expect(pending == Self.pendingBackgroundJobs)
    }

    private func assertMigratedTablesAndIndexes(in db: Database) throws {
        #expect(try db.tableExists("artist_aliases"))
        #expect(try db.tableExists("album_aliases"))
        #expect(try db.tableExists("playback_journal_cursor"))
        #expect(try !db.tableExists("pinned_items"))
        let indexes = try Set(["albums", "artists", "tracks"].flatMap { try db.indexes(on: $0).map(\.name) })
        #expect(indexes.isSuperset(of: ["idx_albums_listing", "idx_artists_listing", "idx_tracks_play_count", "idx_tracks_filename"]))

        let allIndexes = try Set(
            ["albums", "artists", "tracks", "playlist_tracks", "track_artists", "album_artists"]
                .flatMap { try db.indexes(on: $0).map(\.name) }
        )
        #expect(allIndexes.isDisjoint(with: Self.v21DroppedIndexes))
        #expect(allIndexes.contains("idx_tracks_primary_track_id"))
        #expect(allIndexes.contains("idx_tracks_duplicate_group_id"))
        #expect(allIndexes.contains("idx_playlist_tracks_playlist_position"))
        let analyzedTables = try String.fetchSet(db, sql: "SELECT DISTINCT tbl FROM sqlite_stat1")
        #expect(analyzedTables.isSuperset(of: ["tracks", "albums", "artists", "playlist_tracks"]))
    }

    // MARK: - Fixtures

    private struct SeedTrack {
        let path: String
        let title: String
        let artist: String
        let favorite: Bool
        let plays: Int
        let duplicate: Bool
    }

    /// Rows as the v1 schema stores them, written with SQL because the app's
    /// record types already encode columns later migrations add.
    private func insertFirstSchemaLibrary(_ db: Database, dateAdded: Date) throws {
        let now = Date(timeIntervalSince1970: 1_600_000_000)
        let (folderId, albumId) = try insertSeedFolderArtistsAndAlbum(db, now: now)
        try insertSeedTracks(db, folderId: folderId, albumId: albumId, dateAdded: dateAdded)
        try insertSeedMixAndLegacySmartPlaylists(db, now: now)
    }

    private func insertSeedFolderArtistsAndAlbum(_ db: Database, now: Date) throws -> (folderId: Int64, albumId: Int64) {
        try db.execute(
            sql: "INSERT INTO folders (name, path, track_count, date_added, date_updated) VALUES ('Music', 'Music', 3, ?, ?)",
            arguments: [now, now]
        )
        let folderId = db.lastInsertedRowID
        try db.execute(
            sql: """
                INSERT INTO artists (name, normalized_name, total_tracks, total_albums, created_at, updated_at)
                VALUES ('Annabel', 'annabel', 2, 1, ?, ?), ('Кино', 'кино', 1, 1, ?, ?)
                """,
            arguments: [now, now, now, now]
        )
        try db.execute(
            sql: "INSERT INTO albums (title, normalized_title, total_tracks, created_at, updated_at) VALUES ('Hand', 'hand', 2, ?, ?)",
            arguments: [now, now]
        )
        return (folderId, db.lastInsertedRowID)
    }

    private func insertSeedTracks(_ db: Database, folderId: Int64, albumId: Int64, dateAdded: Date) throws {
        let tracks = [
            SeedTrack(path: "Music/Annabel - Above Your Hand.mp3", title: "Above Your Hand", artist: "Annabel", favorite: true, plays: 5, duplicate: false),
            SeedTrack(path: "Music/Annabel - Above Your Hand (copy).mp3", title: "Above Your Hand", artist: "Annabel", favorite: false, plays: 0, duplicate: true),
            SeedTrack(path: "Music/Кино - Группа крови.mp3", title: "Группа крови", artist: "Кино", favorite: false, plays: 12, duplicate: false)
        ]
        for track in tracks {
            try db.execute(
                sql: """
                    INSERT INTO tracks (folder_id, album_id, path, filename, title, artist, album, composer, genre, year,
                                        duration, format, date_added, is_favorite, play_count, is_duplicate)
                    VALUES (?, ?, ?, ?, ?, ?, 'Hand', 'Unknown Composer', 'Unknown Genre', 'Unknown Year',
                            180, 'mp3', ?, ?, ?, ?)
                    """,
                arguments: [
                    folderId, albumId, track.path, (track.path as NSString).lastPathComponent,
                    track.title, track.artist, dateAdded, track.favorite, track.plays, track.duplicate
                ]
            )
            let trackId = db.lastInsertedRowID
            try db.execute(
                sql: "INSERT INTO track_artists (track_id, artist_id, role, position) SELECT ?, id, 'artist', 0 FROM artists WHERE name = ?",
                arguments: [trackId, track.artist]
            )
        }
    }

    private func insertSeedMixAndLegacySmartPlaylists(_ db: Database, now: Date) throws {
        try db.execute(
            sql: """
                INSERT INTO playlists (id, name, type, is_user_editable, is_content_editable, date_created, date_modified)
                VALUES ('mix', 'Mix', 'regular', 1, 1, ?, ?)
                """,
            arguments: [now, now]
        )
        try db.execute(
            sql: "INSERT INTO playlist_tracks (playlist_id, track_id, position, date_added) SELECT 'mix', id, id, ? FROM tracks WHERE is_duplicate = 0",
            arguments: [now]
        )
        try db.execute(
            sql: """
                UPDATE playlists SET smart_criteria = REPLACE(smart_criteria, '"condition":"greaterThanOrEqual"', '"condition":"greaterThan"')
                WHERE name = ?
                """,
            arguments: [BuiltInPlaylist.mostPlayed.rawValue]
        )
        let favoritesSql = "UPDATE playlists SET smart_criteria = "
            + "REPLACE(smart_criteria, '\"sortBy\":\"dateFavorited\"', '\"sortBy\":\"dateAdded\"') WHERE name = ?"
        try db.execute(sql: favoritesSql, arguments: [BuiltInPlaylist.favorites.rawValue])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("petrichor-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func searchCount(_ term: String, in db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH ?", arguments: [term]) ?? 0
    }
}

/// The user data a migration must never lose, read with SQL so the snapshot
/// itself does not depend on columns a later migration adds.
private struct LibrarySnapshot: Equatable {
    let tracks: [String]
    let folders: [String]
    let artists: [String]
    let albums: [String]
    let trackArtists: Int
    let playlists: [String]
    let playlistTracks: [String]

    init(_ db: Database) throws {
        tracks = try String.fetchAll(db, sql: """
            SELECT id || '|' || path || '|' || title || '|' || artist || '|' || IFNULL(album_id, '') || '|' ||
                   is_favorite || '|' || play_count || '|' || is_duplicate
            FROM tracks ORDER BY id
            """)
        folders = try String.fetchAll(db, sql: "SELECT id || '|' || path || '|' || track_count FROM folders ORDER BY id")
        artists = try String.fetchAll(db, sql: "SELECT id || '|' || name FROM artists ORDER BY id")
        albums = try String.fetchAll(db, sql: "SELECT id || '|' || title FROM albums ORDER BY id")
        trackArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_artists") ?? 0
        playlists = try String.fetchAll(db, sql: "SELECT id || '|' || name || '|' || type FROM playlists ORDER BY id")
        playlistTracks = try String.fetchAll(
            db, sql: "SELECT playlist_id || '|' || track_id || '|' || position FROM playlist_tracks ORDER BY playlist_id, position"
        )
    }
}

private struct SchemaSnapshot: Equatable {
    let objects: [String]

    init(_ db: Database) throws {
        objects = try String.fetchAll(db, sql: "SELECT type || ' ' || name || ' ' || IFNULL(sql, '') FROM sqlite_master ORDER BY type, name")
    }
}
