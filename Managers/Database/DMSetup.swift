//
// DatabaseManager class extension
//
// This extension contains methods for setting up database schema and seed initial data.
// Updated to use migration helpers and static methods.
//

import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Main Setup Method (Static)
    static func setupDatabaseSchema(in db: Database) throws {
        try createFoldersTable(in: db)
        try createArtistsTable(in: db)
        try createAlbumsTable(in: db)
        try createAlbumArtistsTable(in: db)
        try createGenresTable(in: db)
        try createTracksTable(in: db)
        try createPlaylistsTable(in: db)
        try createPlaylistTracksTable(in: db)
        try createTrackArtistsTable(in: db)
        try createTrackGenresTable(in: db)
        try createArtistAliasesTable(in: db)
        try createAlbumAliasesTable(in: db)
        try createInternetRadioTable(in: db)
        try createPlaylistStationsTable(in: db)
        try createIndices(in: db)
        try createFTSTable(in: db)
        try seedDefaultPlaylists(in: db)

        Logger.info("Database schema setup completed")
    }

    // MARK: - Folders Table
    static func createFoldersTable(in db: Database) throws {
        try db.createTableIfNotExists("folders") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("path", .text).notNull().unique()
            t.column("track_count", .integer).notNull().defaults(to: 0)
            t.column("date_added", .datetime).notNull()
            t.column("date_updated", .datetime).notNull()
            t.column("bookmark_data", .blob)
        }
        Logger.info("Created `folders` table")
    }

    // MARK: - Artists Table
    static func createArtistsTable(in db: Database) throws {
        try db.createTableIfNotExists("artists") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("normalized_name", .text).notNull()
            t.column("sort_name", .text)
            t.column("artwork_data", .blob)
            t.column("artwork_thumbnail", .blob)
            addArtistMetadataColumns(to: t)
            t.column("total_tracks", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("total_albums", .integer).notNull().defaults(to: 0).check { $0 >= 0 }
            t.column("created_at", .datetime).notNull()
            t.column("updated_at", .datetime).notNull()
        }
        Logger.info("Created `artists` table")
    }

    private static func addArtistMetadataColumns(to t: TableDefinition) {
        t.column("bio", .text)
        t.column("bio_source", .text)
        t.column("bio_updated_at", .datetime)
        t.column("image_url", .text)
        t.column("image_source", .text)
        t.column("image_updated_at", .datetime)
        t.column("discogs_id", .text)
        t.column("musicbrainz_id", .text)
        t.column("spotify_id", .text)
        t.column("apple_music_id", .text)
        t.column("country", .text)
        t.column("formed_year", .integer)
        t.column("disbanded_year", .integer)
        t.column("genres", .text)
        t.column("websites", .text)
        t.column("members", .text)
    }

    // MARK: - Albums Table
    static func createAlbumsTable(in db: Database) throws {
        try db.createTableIfNotExists("albums") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("title", .text).notNull()
            t.column("normalized_title", .text).notNull()
            t.column("sort_title", .text)
            t.column("artwork_data", .blob)
            t.column("artwork_thumbnail", .blob)
            t.column("release_date", .text)
            t.column("release_year", .integer).check { $0 == nil || ($0 >= 1900 && $0 <= 2100) }
            t.column("album_type", .text)
            t.column("total_tracks", .integer).check { $0 == nil || $0 >= 0 }
            t.column("total_discs", .integer).check { $0 == nil || $0 >= 0 }
            addAlbumMetadataColumns(to: t)
            t.column("created_at", .datetime).notNull()
            t.column("updated_at", .datetime).notNull()
        }
        Logger.info("Created `albums` table")
    }

    private static func addAlbumMetadataColumns(to t: TableDefinition) {
        t.column("description", .text)
        t.column("review", .text)
        t.column("review_source", .text)
        t.column("cover_art_url", .text)
        t.column("thumbnail_url", .text)
        t.column("discogs_id", .text)
        t.column("musicbrainz_id", .text)
        t.column("spotify_id", .text)
        t.column("apple_music_id", .text)
        t.column("label", .text)
        t.column("catalog_number", .text)
        t.column("barcode", .text)
        t.column("genres", .text)
    }

    // MARK: - Album Artists Junction Table
    static func createAlbumArtistsTable(in db: Database) throws {
        try db.createTableIfNotExists("album_artists") { t in
            t.column("album_id", .integer).notNull().references("albums", onDelete: .cascade)
            t.column("artist_id", .integer).notNull().references("artists", onDelete: .cascade)
            t.column("role", .text).notNull().defaults(to: "primary")
            t.column("position", .integer).notNull().defaults(to: 0)
            t.primaryKey(["album_id", "artist_id", "role"])
        }
        Logger.info("Created `album_artists` table")
    }

    // MARK: - Genres Table
    static func createGenresTable(in db: Database) throws {
        try db.createTableIfNotExists("genres") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull().unique()
        }
        Logger.info("Created `genres` table")
    }

    // MARK: - Tracks Table
    static func createTracksTable(in db: Database) throws {
        try db.createTableIfNotExists("tracks") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("folder_id", .integer).notNull().references("folders", onDelete: .cascade)
            t.column("album_id", .integer).references("albums", onDelete: .setNull)
            t.column("path", .text).notNull().unique()
            t.column("filename", .text).notNull()
            addTrackCoreMetadataColumns(to: t)
            addTrackPlaybackAndDuplicateColumns(to: t)
            addTrackExtendedMetadataColumns(to: t)
        }
        Logger.info("Created `tracks` table")
    }

    private static func addTrackCoreMetadataColumns(to t: TableDefinition) {
        t.column("title", .text)
        t.column("artist", .text)
        t.column("album", .text)
        t.column("composer", .text)
        t.column("genre", .text)
        t.column("year", .text)
        t.column("duration", .double).check { $0 >= 0 }
        t.column("format", .text)
        t.column("file_size", .integer)
        t.column("date_added", .datetime).notNull()
        t.column("date_modified", .datetime)
        t.column("track_artwork_data", .blob)
    }

    private static func addTrackPlaybackAndDuplicateColumns(to t: TableDefinition) {
        t.column("is_favorite", .boolean).notNull().defaults(to: false)
        t.column("date_favorited", .datetime)
        t.column("play_count", .integer).notNull().defaults(to: 0)
        t.column("last_played_date", .datetime)
        t.column("is_duplicate", .boolean).notNull().defaults(to: false)
        t.column("primary_track_id", .integer).references("tracks", column: "id", onDelete: .setNull)
        t.column("duplicate_group_id", .text)
    }

    private static func addTrackExtendedMetadataColumns(to t: TableDefinition) {
        t.column("album_artist", .text)
        t.column("track_number", .integer)
        t.column("total_tracks", .integer)
        t.column("disc_number", .integer)
        t.column("total_discs", .integer)
        t.column("rating", .integer).check { $0 == nil || ($0 >= 0 && $0 <= 5) }
        t.column("compilation", .boolean).defaults(to: false)
        t.column("release_date", .text)
        t.column("original_release_date", .text)
        t.column("bpm", .integer)
        t.column("media_type", .text)
        t.column("bitrate", .integer).check { $0 == nil || $0 > 0 }
        t.column("sample_rate", .integer)
        t.column("channels", .integer)
        t.column("codec", .text)
        t.column("bit_depth", .integer)
        t.column("sort_title", .text)
        t.column("sort_artist", .text)
        t.column("sort_album", .text)
        t.column("sort_album_artist", .text)
        t.column("extended_metadata", .text)
    }

    // MARK: - Playlists Table
    static func createPlaylistsTable(in db: Database) throws {
        try db.createTableIfNotExists("playlists") { t in
            t.column("id", .text).primaryKey()
            t.column("name", .text).notNull()
            t.column("type", .text).notNull()
            t.column("is_user_editable", .boolean).notNull()
            t.column("is_content_editable", .boolean).notNull()
            t.column("date_created", .datetime).notNull()
            t.column("date_modified", .datetime).notNull()
            t.column("cover_artwork_data", .blob)
            t.column("smart_criteria", .text)
            t.column("sort_order", .integer).notNull().defaults(to: 0)
        }
        Logger.info("Created `playlists` table")
    }

    // MARK: - Playlist Tracks Table
    static func createPlaylistTracksTable(in db: Database) throws {
        try db.createTableIfNotExists("playlist_tracks") { t in
            t.column("playlist_id", .text).notNull().references("playlists", column: "id", onDelete: .cascade)
            t.column("track_id", .integer).notNull().references("tracks", column: "id", onDelete: .cascade)
            t.column("position", .integer).notNull()
            t.column("date_added", .datetime).notNull()
            t.primaryKey(["playlist_id", "track_id"])
        }
        Logger.info("Created `playlist_tracks` table")
    }

    // MARK: - Track Artists & Genres Junction Tables
    static func createTrackArtistsTable(in db: Database) throws {
        try db.createTableIfNotExists("track_artists") { t in
            t.column("track_id", .integer).notNull().references("tracks", onDelete: .cascade)
            t.column("artist_id", .integer).notNull().references("artists", onDelete: .cascade)
            t.column("role", .text).notNull().defaults(to: "artist")
            t.column("position", .integer).notNull().defaults(to: 0)
            t.primaryKey(["track_id", "artist_id", "role"])
        }
        Logger.info("Created `track_artists` table")
    }

    static func createTrackGenresTable(in db: Database) throws {
        try db.createTableIfNotExists("track_genres") { t in
            t.column("track_id", .integer).notNull().references("tracks", onDelete: .cascade)
            t.column("genre_id", .integer).notNull().references("genres", onDelete: .cascade)
            t.primaryKey(["track_id", "genre_id"])
        }
        Logger.info("Created `track_genres` table")
    }

    // MARK: - Alias Tables
    // Maps normalized old names/keys to canonical IDs so manual merges survive re-ingestion.
    static func createArtistAliasesTable(in db: Database) throws {
        try db.createTableIfNotExists("artist_aliases") { t in
            t.column("normalized_alias", .text).primaryKey()
            t.column("display_name", .text).notNull()
            t.column("canonical_artist_id", .integer).notNull().references("artists", onDelete: .cascade)
            t.column("created_at", .datetime).notNull()
        }
        Logger.info("Created `artist_aliases` table")
    }

    static func createAlbumAliasesTable(in db: Database) throws {
        try db.createTableIfNotExists("album_aliases") { t in
            t.column("normalized_key", .text).primaryKey()
            t.column("display_title", .text).notNull()
            t.column("canonical_album_id", .integer).notNull().references("albums", onDelete: .cascade)
            t.column("created_at", .datetime).notNull()
        }
        Logger.info("Created `album_aliases` table")
    }
}
