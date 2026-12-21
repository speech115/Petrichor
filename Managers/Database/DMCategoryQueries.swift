//
// DatabaseManager class extension
//
// This extension contains all the methods for querying category items for
// Album, Artist, Album artist, Composer, Genre, Decades, and Years.
//

import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Helper Methods
    
    func rowToFilterItem(_ row: Row, filterType: LibraryFilterType) -> LibraryFilterItem {
        let name = row["name"] as? String ?? ""
        let columnName = (filterType == .decades) ? "decade" : "name"
        let actualName = row[columnName] as? String ?? name
        
        let count: Int
        if let count64 = row["track_count"] as? Int64 {
            count = Int(count64)
        } else if let countInt = row["track_count"] as? Int {
            count = countInt
        } else {
            count = 0
        }
        
        // Albums carry their id so a merge can target the exact album (titles aren't unique).
        let albumId: Int64? = filterType == .albums ? row["id"] : nil

        return LibraryFilterItem(
            name: actualName,
            count: count,
            filterType: filterType,
            albumId: albumId
        )
    }
    
    // MARK: - Library - Filter Items
    
    /// Get artist filter items with counts
    func getArtistFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND t.is_duplicate = 0" : ""
                
                let sql = """
                    SELECT a.name, a.sort_name, counts.trackCount AS track_count
                    FROM artists a INDEXED BY idx_artists_listing
                    JOIN (\(Self.artistTrackCounts(role: "artist", hideDuplicates: hideDuplicates))) counts
                        ON counts.artist_id = a.id
                    WHERE a.total_tracks >= 0
                    
                    UNION ALL
                    
                    SELECT
                        'Unknown Artist' as name,
                        'Unknown Artist' as sort_name,
                        COUNT(*) as track_count
                    FROM tracks t
                    WHERE t.artist = 'Unknown Artist' \(duplicateClause)
                    HAVING COUNT(*) > 0
                    
                    ORDER BY sort_name COLLATE NOCASE
                    """
                
                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .artists) }
            }
        } catch {
            Logger.error("Failed to get artist filter items: \(error)")
            return []
        }
    }
    
    /// Get album filter items with counts
    func getAlbumFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let sql = Self.albumFilterItemsSQL(hideDuplicates: hideDuplicates)
                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .albums) }
            }
        } catch {
            Logger.error("Failed to get album filter items: \(error)")
            return []
        }
    }

    static func albumFilterItemsSQL(hideDuplicates: Bool) -> String {
        let albumsQuery = albumsFilterSelectSQL(hideDuplicates: hideDuplicates)
        let duplicateClause = hideDuplicates ? "AND t.is_duplicate = 0" : ""
        let unknownAlbumQuery = """
            SELECT
                'Unknown Album' as name,
                'Unknown Album' as sort_title,
                COUNT(*) as track_count,
                NULL as id
            FROM tracks t
            WHERE t.album = 'Unknown Album' \(duplicateClause)
            GROUP BY t.album
        """

        return """
            \(albumsQuery)
            UNION ALL
            \(unknownAlbumQuery)
            ORDER BY sort_title COLLATE NOCASE
        """
    }

    private static func albumsFilterSelectSQL(hideDuplicates: Bool) -> String {
        if hideDuplicates {
            // CROSS JOIN locks outer -> idx_albums_listing and inner -> idx_tracks_album_id_duplicate,
            // preventing SQLite from inverting into nested scans under stale sqlite_stat1.
            return """
                SELECT
                    a.title as name,
                    a.sort_title,
                    COUNT(*) as track_count,
                    a.id as id
                FROM albums a INDEXED BY idx_albums_listing
                CROSS JOIN tracks t INDEXED BY idx_tracks_album_id_duplicate
                    ON t.album_id = a.id AND t.is_duplicate = 0
                GROUP BY a.id, a.title, a.sort_title
                """
        }
        return """
            SELECT
                title as name,
                sort_title,
                total_tracks as track_count,
                id
            FROM albums
            WHERE total_tracks > 0
            """
    }

    /// Get album artist filter items with counts
    func getAlbumArtistFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND t.is_duplicate = 0" : ""
                
                let sql = """
                    SELECT a.name, a.sort_name, counts.trackCount AS track_count
                    FROM artists a INDEXED BY idx_artists_listing
                    JOIN (\(Self.artistTrackCounts(role: "album_artist", hideDuplicates: hideDuplicates))) counts
                        ON counts.artist_id = a.id
                    WHERE a.total_tracks >= 0
                    
                    UNION ALL
                    
                    SELECT
                        'Unknown Album Artist' as name,
                        'Unknown Album Artist' as sort_name,
                        COUNT(*) as track_count
                    FROM tracks t
                    WHERE t.album_artist = 'Unknown Album Artist' \(duplicateClause)
                    HAVING COUNT(*) > 0
                    
                    ORDER BY sort_name COLLATE NOCASE
                    """
                
                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .albumArtists) }
            }
        } catch {
            Logger.error("Failed to get album artist filter items: \(error)")
            return []
        }
    }

    /// Get composer filter items with counts
    func getComposerFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND t.is_duplicate = 0" : ""
                
                let sql = """
                    SELECT a.name, a.sort_name, counts.trackCount AS track_count
                    FROM artists a INDEXED BY idx_artists_listing
                    JOIN (\(Self.artistTrackCounts(role: "composer", hideDuplicates: hideDuplicates))) counts
                        ON counts.artist_id = a.id
                    WHERE a.total_tracks >= 0
                    
                    UNION ALL
                    
                    SELECT
                        'Unknown Composer' as name,
                        'Unknown Composer' as sort_name,
                        COUNT(*) as track_count
                    FROM tracks t
                    WHERE t.composer = 'Unknown Composer' \(duplicateClause)
                    HAVING COUNT(*) > 0
                    
                    ORDER BY sort_name COLLATE NOCASE
                    """
                
                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .composers) }
            }
        } catch {
            Logger.error("Failed to get composer filter items: \(error)")
            return []
        }
    }
}
