import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Internet Radio Tables

    static func createInternetRadioTable(in db: Database) throws {
        try db.createTableIfNotExists("internet_radio") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("stream_url", .text).notNull()
            t.column("description", .text)
            t.column("artwork_data", .blob)
            // radio-browser's stable station identity, used to avoid re-adding a station
            t.column("station_uuid", .text)
            t.column("favicon_url", .text)
            t.column("homepage_url", .text)
            t.column("tags", .text)
            t.column("country", .text)
            t.column("country_code", .text)
            t.column("language", .text)
            t.column("codec", .text)
            t.column("bitrate", .integer)
            t.column("votes", .integer)
            t.column("play_count", .integer).notNull().defaults(to: 0)
            t.column("last_played", .datetime)
            t.column("date_added", .datetime).notNull()
            t.column("date_modified", .datetime).notNull()
        }
        Logger.info("Created `internet_radio` table")
    }

    static func createPlaylistStationsTable(in db: Database) throws {
        try db.createTableIfNotExists("playlist_stations") { t in
            t.column("playlist_id", .text).notNull().references("playlists", column: "id", onDelete: .cascade)
            t.column("station_id", .integer).notNull().references("internet_radio", column: "id", onDelete: .cascade)
            t.column("position", .integer).notNull()
            t.column("date_added", .datetime).notNull()
            t.primaryKey(["playlist_id", "station_id"])
        }
        Logger.info("Created `playlist_stations` table")
    }

    // MARK: - FTS5 Search Table

    static func createFTSTable(in db: Database) throws {
        try db.create(virtualTable: "tracks_fts", ifNotExists: true, using: FTS5()) { t in
            t.column("track_id").notIndexed()
            t.column("title")
            t.column("artist")
            t.column("album")
            t.column("album_artist")
            t.column("composer")
            t.column("genre")
            t.column("year")

            t.tokenizer = .unicode61()
        }

        try createFTSTriggers(in: db)
        try populateFTSTable(in: db)
        Logger.info("Created FTS5 `tracks_fts` table")
    }

    private static func createFTSTriggers(in db: Database) throws {
        try createFTSInsertTrigger(in: db)
        try createFTSUpdateTrigger(in: db)
        try createFTSDeleteTrigger(in: db)
        Logger.info("Created FTS5 `tracks_fts` triggers")
    }

    private static func createFTSInsertTrigger(in db: Database) throws {
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS tracks_fts_insert
            AFTER INSERT ON tracks
            BEGIN
                INSERT INTO tracks_fts(
                    rowid, track_id, title, artist, album, album_artist, composer, genre, year
                ) VALUES (
                    NEW.id, NEW.id, NEW.title, NEW.artist, NEW.album, NEW.album_artist, NEW.composer, NEW.genre, NEW.year
                );
            END
        """)
    }

    private static func createFTSUpdateTrigger(in db: Database) throws {
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS tracks_fts_update
            AFTER UPDATE ON tracks
            BEGIN
                UPDATE tracks_fts SET
                    title = NEW.title,
                    artist = NEW.artist,
                    album = NEW.album,
                    album_artist = NEW.album_artist,
                    composer = NEW.composer,
                    genre = NEW.genre,
                    year = NEW.year
                WHERE rowid = NEW.id;
            END
        """)
    }

    private static func createFTSDeleteTrigger(in db: Database) throws {
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS tracks_fts_delete
            AFTER DELETE ON tracks
            BEGIN
                DELETE FROM tracks_fts WHERE rowid = OLD.id;
            END
        """)
    }

    private static func populateFTSTable(in db: Database) throws {
        let ftsCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks_fts") ?? 0
        guard ftsCount == 0 else {
            Logger.info("FTS table already populated with \(ftsCount) entries, skipping population")
            return
        }

        try db.execute(sql: """
            INSERT INTO tracks_fts(
                rowid, track_id, title, artist, album, album_artist, composer, genre, year
            )
            SELECT
                id, id, title, artist, album, album_artist, composer, genre, year
            FROM tracks
        """)
        Logger.info("Populated FTS5 `tracks_fts` table with tracks")
    }

    // MARK: - Seed Default Playlists

    static func seedDefaultPlaylists(in db: Database) throws {
        let playlistCount = try Playlist.fetchCount(db)
        guard playlistCount == 0 else { return }

        Logger.info("Seeding default smart playlists")
        for builtIn in BuiltInPlaylist.allCases {
            let playlist = builtIn.makePlaylist()
            try playlist.insert(db)
            Logger.info("Created default smart playlist: \(playlist.name)")
        }
    }
}
