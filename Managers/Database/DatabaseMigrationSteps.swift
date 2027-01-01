import Foundation
import GRDB

extension DatabaseMigrator {
    static func registerV1ToV5(on migrator: inout GRDB.DatabaseMigrator) {
        migrator.registerMigration("v1_initial_schema") { db in
            let tablesExist = try db.tableExists("tracks")
                || db.tableExists("folders")
                || db.tableExists("artists")
            if !tablesExist {
                try DatabaseManager.setupDatabaseSchema(in: db)
            } else {
                Logger.info("Existing database detected, marking as v1 baseline")
            }
        }
        migrator.registerMigration("v2_add_folder_content_hash") { db in
            try db.alter(table: "folders") { t in t.add(column: "shasum_hash", .text) }
            Logger.info("Added shasum_hash column to folders table")
        }
        migrator.registerMigration("v3_add_category_query_indices", migrate: migrateV3)
        migrator.registerMigration("v4_rebuild_fts_with_unicode61_tokenizer", migrate: migrateV4)
        migrator.registerMigration("v5_add_lossless_column") { db in
            try db.alter(table: "tracks") { t in t.add(column: "lossless", .boolean) }
            Logger.info("v5_add_lossless_column migration completed")
        }
    }

    static func registerV6ToV10(on migrator: inout GRDB.DatabaseMigrator) {
        migrator.registerMigration("v6_update_most_played_criteria", migrate: migrateV6)
        migrator.registerMigration("v7_create_background_migrations_table", migrate: migrateV7)
        migrator.registerMigration("v8_convert_artwork_to_heic") { db in
            try enqueueBackgroundMigration("v8_background_convert_artwork_to_heic", in: db)
            Logger.info("v8_convert_artwork_to_heic: flagged for background artwork conversion")
        }
        migrator.registerMigration("v9_rebuild_artist_associations") { db in
            try enqueueBackgroundMigration("v9_background_rebuild_artist_associations", in: db)
            Logger.info("v9_rebuild_artist_associations: flagged for background artist rebuild")
        }
        migrator.registerMigration("v10_add_filename_index_and_drop_pinned_icon_name") { db in
            try db.createIndexIfNotExists(name: "idx_tracks_filename", table: "tracks", columns: ["filename"])
            Logger.info("v10_add_filename_index_and_drop_pinned_icon_name migration completed")
        }
    }

    static func registerV11ToV15(on migrator: inout GRDB.DatabaseMigrator) {
        migrator.registerMigration("v11_add_merge_support", migrate: migrateV11)
        migrator.registerMigration("v12_backfill_album_artists") { db in
            try enqueueBackgroundMigration("v12_background_backfill_album_artists", in: db)
            Logger.info("v12_backfill_album_artists: flagged for background album-artist backfill")
        }
        migrator.registerMigration("v13_add_artwork_thumbnail") { db in
            try db.addColumnIfNotExists(table: "albums", column: "artwork_thumbnail", type: .blob)
            try db.addColumnIfNotExists(table: "artists", column: "artwork_thumbnail", type: .blob)
            try enqueueBackgroundMigration("v13_background_fill_artwork_thumbnail", in: db)
            Logger.info("v13_add_artwork_thumbnail: added artwork_thumbnail columns and flagged background backfill")
        }
        migrator.registerMigration("v14_playback_journal_cursor", migrate: migrateV14)
        migrator.registerMigration("v15_date_favorited", migrate: migrateV15)
    }

    static func registerV16ToV20(on migrator: inout GRDB.DatabaseMigrator) {
        migrator.registerMigration("v16_artwork_read_performance") { db in
            for identifier in ["v16_background_jpeg_thumbnails", "v16_background_move_artwork_columns_last"] {
                try enqueueBackgroundMigration(identifier, in: db)
            }
            Logger.info("v16_artwork_read_performance: flagged JPEG thumbnails and artwork column move")
        }
        migrator.registerMigration("v17_drop_pinned_items") { db in
            try db.execute(sql: "DROP TABLE IF EXISTS pinned_items")
            Logger.info("v17_drop_pinned_items: dropped pinned_items table")
        }
        migrator.registerMigration("v18_listing_indexes", migrate: migrateV18)
        migrator.registerMigration("v19_renormalize_artist_names") { db in
            let folded = try DatabaseManager.renormalizeArtistNames(in: db)
            Logger.info("v19_renormalize_artist_names: \(folded) duplicate artists folded")
        }
        migrator.registerMigration("v20_discover_exposure", migrate: migrateV20)
        migrator.registerMigration("v21_index_cleanup_and_analyze", migrate: migrateV21)
    }

    @Sendable
    private static func migrateV6(_ db: Database) throws {
        try db.execute(
            sql: """
                UPDATE playlists
                SET smart_criteria = REPLACE(smart_criteria, '"condition":"greaterThan"', '"condition":"greaterThanOrEqual"')
                WHERE name = ? AND type = 'smart'
                """,
            arguments: [BuiltInPlaylist.mostPlayed.rawValue]
        )
        Logger.info("v6_update_most_played_criteria migration completed")
    }

    @Sendable
    private static func migrateV7(_ db: Database) throws {
        try db.create(table: "background_migrations") { t in
            t.column("identifier", .text).primaryKey()
            t.column("completed_at", .datetime)
            t.column("progress", .text)
            t.column("resumable", .boolean).defaults(to: true)
        }
        Logger.info("v7_create_background_migrations_table migration completed")
    }

    @Sendable
    private static func migrateV14(_ db: Database) throws {
        try db.create(table: "playback_journal_cursor") { t in
            t.primaryKey("singleton", .integer)
            t.column("applied_through", .datetime)
        }
        Logger.info("v14_playback_journal_cursor: created singleton cursor table")
    }

    @Sendable
    private static func migrateV20(_ db: Database) throws {
        try db.create(table: "discover_exposure", ifNotExists: true) { t in
            t.column("track_id", .integer).primaryKey().references("tracks", onDelete: .cascade)
            t.column("last_shown_at", .datetime)
            t.column("heard_at", .datetime)
        }
        Logger.info("v20_discover_exposure: created discover_exposure table")
    }

    private static func enqueueBackgroundMigration(_ identifier: String, in db: Database) throws {
        try db.execute(
            sql: "INSERT INTO background_migrations (identifier, resumable) VALUES (?, ?)",
            arguments: [identifier, true]
        )
    }

    @Sendable
    private static func migrateV3(_ db: Database) throws {
        let indices: [(String, String, [String])] = [
            ("idx_track_artists_role_artist", "track_artists", ["role", "artist_id", "track_id"]),
            ("idx_tracks_duplicate_artist", "tracks", ["is_duplicate", "artist"]),
            ("idx_tracks_duplicate_album_artist", "tracks", ["is_duplicate", "album_artist"]),
            ("idx_tracks_duplicate_composer", "tracks", ["is_duplicate", "composer"]),
            ("idx_tracks_duplicate_genre", "tracks", ["is_duplicate", "genre"]),
            ("idx_tracks_duplicate_year", "tracks", ["is_duplicate", "year"]),
            ("idx_album_artists_primary", "album_artists", ["role", "position", "album_id", "artist_id"]),
            ("idx_artists_name_normalized", "artists", ["name", "normalized_name"]),
            ("idx_tracks_album_id_duplicate", "tracks", ["album_id", "is_duplicate", "disc_number", "track_number"]),
            ("idx_tracks_album_name_artist", "tracks", ["album", "album_artist", "is_duplicate", "disc_number", "track_number"]),
        ]
        for (name, table, columns) in indices {
            try db.createIndexIfNotExists(name: name, table: table, columns: columns)
        }
        Logger.info("Created all indices")

        let artistIds = try Artist.select(Artist.Columns.id, as: Int64.self).fetchAll(db)
        for artistId in artistIds {
            let trackCount = try TrackArtist
                .joining(required: TrackArtist.track.filter(Track.Columns.isDuplicate == false))
                .filter(TrackArtist.Columns.artistId == artistId)
                .filter(TrackArtist.Columns.role == TrackArtist.Role.artist)
                .select(TrackArtist.Columns.trackId, as: Int64.self)
                .distinct()
                .fetchCount(db)
            try db.execute(sql: "UPDATE artists SET total_tracks = ? WHERE id = ?", arguments: [trackCount, artistId])
        }
        Logger.info("v3_add_category_query_indices migration completed")
    }

    @Sendable
    private static func migrateV4(_ db: Database) throws {
        Logger.info("Rebuilding FTS table with unicode tokenization without porter stemming...")
        try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_insert")
        try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_update")
        try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_delete")
        try db.execute(sql: "DROP TABLE IF EXISTS tracks_fts")
        try DatabaseManager.createFTSTable(in: db)
        Logger.info("v4_rebuild_fts_with_unicode61_tokenizer migration completed")
    }

    @Sendable
    private static func migrateV11(_ db: Database) throws {
        try DatabaseManager.createArtistAliasesTable(in: db)
        try DatabaseManager.createAlbumAliasesTable(in: db)
        try db.createIndexIfNotExists(name: "idx_artist_aliases_canonical", table: "artist_aliases", columns: ["canonical_artist_id"])
        try db.createIndexIfNotExists(name: "idx_album_aliases_canonical", table: "album_aliases", columns: ["canonical_album_id"])
        Logger.info("v11_add_merge_support migration completed")
    }

    @Sendable
    private static func migrateV15(_ db: Database) throws {
        try db.addColumnIfNotExists(table: "tracks", column: "date_favorited", type: .datetime)
        try db.execute(sql: "UPDATE tracks SET date_favorited = date_added WHERE is_favorite = 1 AND date_favorited IS NULL")
        let favorites = try Playlist
            .filter(Playlist.Columns.name == BuiltInPlaylist.favorites.rawValue)
            .filter(Playlist.Columns.type == PlaylistType.smart.rawValue)
            .fetchAll(db)
        for var playlist in favorites {
            guard let criteria = playlist.smartCriteria else { continue }
            playlist.smartCriteria = SmartPlaylistCriteria(
                matchType: criteria.matchType,
                rules: criteria.rules,
                limit: criteria.limit,
                sortBy: "dateFavorited",
                sortAscending: false,
                autoUpdate: criteria.autoUpdate
            )
            try playlist.update(db)
        }
        Logger.info("v15_date_favorited: column, backfill, Favorites sort newest-first")
    }

    @Sendable
    private static func migrateV18(_ db: Database) throws {
        try db.execute(sql: "CREATE INDEX idx_albums_listing ON albums(total_tracks, title, sort_title, release_year)")
        try db.execute(sql: "CREATE INDEX idx_artists_listing ON artists(total_tracks, name, sort_name, normalized_name)")
        try db.execute(sql: "CREATE INDEX idx_tracks_play_count ON tracks(play_count)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_last_played_date ON tracks(last_played_date)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track_id ON playlist_tracks(track_id)")
        Logger.info("v18_listing_indexes: covering indexes for library lists, recency and play count")
    }

    @Sendable
    private static func migrateV21(_ db: Database) throws {
        let indexesToDrop = [
            "idx_tracks_rating",
            "idx_tracks_compilation",
            "idx_tracks_media_type",
            "idx_tracks_album_id",
            "idx_tracks_album",
            "idx_playlist_tracks_playlist_id",
            "idx_track_artists_track_id",
            "idx_album_artists_album_id",
            "idx_albums_normalized_title",
        ]
        for index in indexesToDrop {
            try db.execute(sql: "DROP INDEX IF EXISTS \(index)")
        }
        let indexesToEnsure: [(String, String, [String])] = [
            ("idx_tracks_primary_track_id", "tracks", ["primary_track_id"]),
            ("idx_tracks_duplicate_group_id", "tracks", ["duplicate_group_id"]),
            ("idx_playlist_tracks_playlist_position", "playlist_tracks", ["playlist_id", "position", "track_id"]),
        ]
        for (name, table, columns) in indexesToEnsure {
            try db.createIndexIfNotExists(name: name, table: table, columns: columns)
        }
        try db.execute(sql: "ANALYZE")
        Logger.info("v21_index_cleanup_and_analyze: dropped 9 indexes, added playlist_tracks covering index, ran ANALYZE")
    }
}
