import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Create All Indices

    static func createIndices(in db: Database) throws {
        try createCoreTrackIndices(in: db)
        try createCompositeTrackIndices(in: db)
        try createEntityAndJunctionIndices(in: db)
        try createInternetRadioIndices(in: db)

        // Merge alias indices for re-pointing aliases when a canonical entity is merged
        try db.createIndexIfNotExists(name: "idx_artist_aliases_canonical", table: "artist_aliases", columns: ["canonical_artist_id"])
        try db.createIndexIfNotExists(name: "idx_album_aliases_canonical", table: "album_aliases", columns: ["canonical_album_id"])
        Logger.info("Created column indices")
    }

    private static func createCoreTrackIndices(in db: Database) throws {
        let singleColumns: [(String, [String])] = [
            ("idx_tracks_folder_id", ["folder_id"]),
            ("idx_tracks_album_id", ["album_id"]),
            ("idx_tracks_artist", ["artist"]),
            ("idx_tracks_album", ["album"]),
            ("idx_tracks_composer", ["composer"]),
            ("idx_tracks_genre", ["genre"]),
            ("idx_tracks_year", ["year"]),
            ("idx_tracks_album_artist", ["album_artist"]),
            ("idx_tracks_is_favorite", ["is_favorite"]),
            ("idx_tracks_rating", ["rating"]),
            ("idx_tracks_compilation", ["compilation"]),
            ("idx_tracks_media_type", ["media_type"]),
            ("idx_tracks_primary_track_id", ["primary_track_id"]),
            ("idx_tracks_is_duplicate", ["is_duplicate"]),
            ("idx_tracks_duplicate_group_id", ["duplicate_group_id"]),
            ("idx_tracks_last_played_date", ["last_played_date"]),
        ]
        for (name, columns) in singleColumns {
            try db.createIndexIfNotExists(name: name, table: "tracks", columns: columns)
        }
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_filename_lower ON tracks(LOWER(filename))")
    }

    private static func createCompositeTrackIndices(in db: Database) throws {
        let compositeIndices: [(String, [String])] = [
            ("idx_tracks_duplicate_artist", ["is_duplicate", "artist"]),
            ("idx_tracks_duplicate_album_artist", ["is_duplicate", "album_artist"]),
            ("idx_tracks_duplicate_composer", ["is_duplicate", "composer"]),
            ("idx_tracks_duplicate_genre", ["is_duplicate", "genre"]),
            ("idx_tracks_duplicate_last_played", ["is_duplicate", "last_played_date"]),
            ("idx_tracks_duplicate_play_count", ["is_duplicate", "play_count"]),
            ("idx_tracks_duplicate_year", ["is_duplicate", "year"]),
            ("idx_tracks_album_id_duplicate", ["album_id", "is_duplicate", "disc_number", "track_number"]),
            ("idx_tracks_album_name_artist", ["album", "album_artist", "is_duplicate", "disc_number", "track_number"]),
        ]
        for (name, columns) in compositeIndices {
            try db.createIndexIfNotExists(name: name, table: "tracks", columns: columns)
        }
    }

    private static func createEntityAndJunctionIndices(in db: Database) throws {
        try db.createIndexIfNotExists(
            name: "idx_artists_normalized_name_unique", table: "artists", columns: ["normalized_name"], unique: true
        )
        let tableIndices: [(String, String, [String])] = [
            ("idx_artists_name_normalized", "artists", ["name", "normalized_name"]),
            ("idx_albums_title_year", "albums", ["normalized_title", "release_year"]),
            ("idx_albums_normalized_title", "albums", ["normalized_title"]),
            ("idx_albums_release_year", "albums", ["release_year"]),
            ("idx_album_artists_album_id", "album_artists", ["album_id"]),
            ("idx_album_artists_artist_id", "album_artists", ["artist_id"]),
            ("idx_album_artists_primary", "album_artists", ["role", "position", "album_id", "artist_id"]),
            ("idx_playlist_tracks_playlist_id", "playlist_tracks", ["playlist_id"]),
            ("idx_playlist_tracks_track_id", "playlist_tracks", ["track_id"]),
            ("idx_track_artists_artist_id", "track_artists", ["artist_id"]),
            ("idx_track_artists_track_id", "track_artists", ["track_id"]),
            ("idx_track_artists_role_artist", "track_artists", ["role", "artist_id", "track_id"]),
            ("idx_track_genres_genre_id", "track_genres", ["genre_id"]),
        ]
        for (name, table, columns) in tableIndices {
            try db.createIndexIfNotExists(name: name, table: table, columns: columns)
        }
    }

    static func createInternetRadioIndices(in db: Database) throws {
        let indices: [(String, String, [String])] = [
            ("idx_internet_radio_name", "internet_radio", ["name"]),
            ("idx_internet_radio_station_uuid", "internet_radio", ["station_uuid"]),
            ("idx_internet_radio_last_played", "internet_radio", ["last_played"]),
            ("idx_playlist_stations_playlist_position", "playlist_stations", ["playlist_id", "position"]),
            ("idx_playlist_stations_station_id", "playlist_stations", ["station_id"]),
        ]
        for (name, table, columns) in indices {
            try db.createIndexIfNotExists(name: name, table: table, columns: columns)
        }
    }
}
