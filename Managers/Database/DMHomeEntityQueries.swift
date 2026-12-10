import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Home - Entities

    /// Get all artist entities
    func getArtistEntities() -> [ArtistEntity] {
        do {
            return try dbQueue.read { db in
                // Live count honoring the hide-duplicates setting, so the grid matches the detail view.
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let sql = """
                    SELECT a.name, counts.trackCount
                    FROM artists a INDEXED BY idx_artists_listing
                    JOIN (\(Self.artistTrackCounts(role: "artist", hideDuplicates: hideDuplicates))) counts
                        ON counts.artist_id = a.id
                    WHERE a.total_tracks >= 0
                    ORDER BY a.sort_name, a.id
                """

                return try Row.fetchAll(db, sql: sql).map { row in
                    ArtistEntity(name: row["name"], trackCount: row["trackCount"] ?? 0)
                }
            }
        } catch {
            Logger.error("Failed to get artist entities: \(error)")
            return []
        }
    }

    /// Get all album entities without N+1 queries
    func getAlbumEntities() -> [AlbumEntity] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let sql = albumEntitiesSQL(hideDuplicates: hideDuplicates)
                return try Row.fetchAll(db, sql: sql).map { row in
                    AlbumEntity(
                        name: row["title"],
                        trackCount: row["trackCount"] ?? 0,
                        albumId: row["id"],
                        year: (row["release_year"] as Int?).map { String($0) } ?? "",
                        artistName: row["artistName"]
                    )
                }
            }
        } catch {
            Logger.error("Failed to get album entities: \(error)")
            return []
        }
    }

    private func albumEntitiesSQL(hideDuplicates: Bool) -> String {
        // `+` keeps the planner on the covering album_id index.
        let duplicateClause = hideDuplicates ? "AND +is_duplicate = 0" : ""
        // Driven by covering indexes rather than artwork-heavy album/artist rows.
        return """
            SELECT
                a.id,
                a.title,
                counts.trackCount,
                a.release_year,
                COALESCE(
                    primaryArtist.name,
                    (SELECT COALESCE(NULLIF(MAX(album_artist), ''), MAX(artist))
                     FROM tracks WHERE album_id = a.id \(duplicateClause))
                ) AS artistName
            FROM albums a INDEXED BY idx_albums_listing
            JOIN (
                SELECT album_id, COUNT(*) AS trackCount
                FROM tracks
                WHERE album_id IS NOT NULL \(duplicateClause)
                GROUP BY album_id
            ) counts ON counts.album_id = a.id
            LEFT JOIN (
                SELECT album_artists.album_id, artists.name, MIN(album_artists.position)
                FROM album_artists
                JOIN artists INDEXED BY idx_artists_listing ON artists.id = album_artists.artist_id
                WHERE album_artists.role = 'primary' AND artists.total_tracks >= 0
                GROUP BY album_artists.album_id
            ) primaryArtist ON primaryArtist.album_id = a.id
            WHERE a.total_tracks >= 0
            ORDER BY a.sort_title, a.id
        """
    }

    /// Tracks per artist in one role, counted on the narrow join table.
    static func artistTrackCounts(role: String, hideDuplicates: Bool) -> String {
        let duplicateClause = hideDuplicates ? "AND track_id IN (SELECT id FROM tracks WHERE is_duplicate = 0)" : ""
        return """
            SELECT artist_id, COUNT(DISTINCT track_id) AS trackCount
            FROM track_artists
            WHERE role = '\(role)' \(duplicateClause)
            GROUP BY artist_id
            """
    }

    // MARK: - Home Feed Narrow Snapshot

    struct HomeFeedSignalRow: Sendable {
        let trackId: Int64
        let albumId: Int64?
        let artist: String
        let playCount: Int
        let lastPlayedDate: Date?
        let dateAdded: Date?
        let isFavorite: Bool
    }

    struct HomeFeedAlbumMeta: Sendable {
        let albumId: Int64
        let title: String
        let year: String
        let artistName: String?
        let artworkThumbnail: Data?
        let artworkData: Data?
    }

    /// Reads the narrow columns `HomeFeedBuilder` needs plus canonical artist links
    /// in a single read transaction, skipping full `Track` decoding and `URL` creation.
    func getHomeFeedInputs() -> (rows: [HomeFeedSignalRow], canonicalArtistsByTrack: [Int64: [String]]) {
        do {
            return try dbQueue.read { db in
                let signalRows = try fetchHomeFeedSignalRows(in: db)
                let canonical = try fetchCanonicalArtists(in: db)
                return (signalRows, canonical)
            }
        } catch {
            Logger.error("Failed to fetch home feed inputs: \(error)")
            return ([], [:])
        }
    }

    private func fetchHomeFeedSignalRows(in db: Database) throws -> [HomeFeedSignalRow] {
        let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
        let whereClause = hideDuplicates ? "WHERE is_duplicate = 0" : ""
        let sql = """
            SELECT id, album_id, artist, play_count, last_played_date, date_added, is_favorite
            FROM tracks
            \(whereClause)
            """
        var rows: [HomeFeedSignalRow] = []
        let cursor = try Row.fetchCursor(db, sql: sql)
        while let row = try cursor.next() {
            rows.append(HomeFeedSignalRow(
                trackId: row[0],
                albumId: row[1],
                artist: row[2],
                playCount: row[3],
                lastPlayedDate: row[4],
                dateAdded: row[5],
                isFavorite: row[6]
            ))
        }
        return rows
    }

    private func fetchCanonicalArtists(in db: Database) throws -> [Int64: [String]] {
        let sql = """
            SELECT ta.track_id, a.name
            FROM track_artists ta
            JOIN artists a INDEXED BY idx_artists_listing ON a.id = ta.artist_id
            WHERE ta.role = ? AND a.total_tracks >= 0
            """
        var canonical: [Int64: [String]] = [:]
        let cursor = try Row.fetchCursor(db, sql: sql, arguments: [TrackArtist.Role.artist])
        while let row = try cursor.next() {
            let trackId: Int64 = row[0]
            let name: String = row[1]
            canonical[trackId, default: []].append(name)
        }
        return canonical
    }

    /// Fetches display metadata and thumbnails for the small set of albums selected for
    /// Home shelves in one read transaction.
    func getHomeFeedAlbumMetadata(albumIDs: [Int64]) -> [Int64: HomeFeedAlbumMeta] {
        guard !albumIDs.isEmpty else { return [:] }
        do {
            return try dbQueue.read { db in
                let placeholders = Array(repeating: "?", count: albumIDs.count).joined(separator: ", ")
                let sql = homeFeedAlbumMetadataSQL(placeholders: placeholders)
                var result: [Int64: HomeFeedAlbumMeta] = [:]
                let rows = try Row.fetchCursor(db, sql: sql, arguments: StatementArguments(albumIDs))
                while let row = try rows.next() {
                    let meta = decodeHomeFeedAlbumMeta(row: row)
                    result[meta.albumId] = meta
                }
                return result
            }
        } catch {
            Logger.error("Failed to fetch home feed album metadata: \(error)")
            return [:]
        }
    }

    private func homeFeedAlbumMetadataSQL(placeholders: String) -> String {
        """
        SELECT a.id, a.title, a.release_year,
               COALESCE(
                   a.artwork_thumbnail,
                   (SELECT t.track_artwork_data FROM tracks t
                    WHERE t.album_id = a.id AND t.track_artwork_data IS NOT NULL LIMIT 1)
               ) AS artwork_thumbnail,
               (SELECT COALESCE(NULLIF(MAX(t.album_artist), ''), MAX(t.artist))
                FROM tracks t WHERE t.album_id = a.id) AS artist_name,
               (SELECT MAX(t.year) FROM tracks t WHERE t.album_id = a.id) AS track_year
        FROM albums a
        WHERE a.id IN (\(placeholders))
        """
    }

    private func decodeHomeFeedAlbumMeta(row: Row) -> HomeFeedAlbumMeta {
        let releaseYear: Int? = row[2]
        let trackYear: String? = row[5]
        return HomeFeedAlbumMeta(
            albumId: row[0],
            title: row[1],
            year: releaseYear.map(String.init) ?? trackYear ?? "",
            artistName: row[4],
            artworkThumbnail: row[3],
            artworkData: nil
        )
    }
}
