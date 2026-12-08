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
}
