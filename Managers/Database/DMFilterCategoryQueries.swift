import Foundation
import GRDB

extension DatabaseManager {
    /// Get genre filter items with counts
    func getGenreFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND is_duplicate = 0" : ""

                let sql = """
                    SELECT
                        genre as name,
                        COUNT(*) as track_count
                    FROM tracks
                    WHERE genre IS NOT NULL AND genre != '' AND genre != 'Unknown Genre' \(duplicateClause)
                    GROUP BY genre

                    UNION ALL

                    SELECT
                        'Unknown Genre' as name,
                        COUNT(*) as track_count
                    FROM tracks
                    WHERE (genre IS NULL OR genre = '' OR genre = 'Unknown Genre') \(duplicateClause)
                    HAVING COUNT(*) > 0

                    ORDER BY name COLLATE NOCASE
                """

                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .genres) }
            }
        } catch {
            Logger.error("Failed to get genre filter items: \(error)")
            return []
        }
    }

    /// Get decade filter items with counts
    func getDecadeFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND is_duplicate = 0" : ""

                let sql = """
                    SELECT
                        CASE
                            WHEN year IS NULL OR year = '' OR year = 'Unknown Year' THEN 'Unknown Decade'
                            ELSE SUBSTR(year, 1, 3) || '0s'
                        END as decade,
                        COUNT(*) as track_count
                    FROM tracks
                    WHERE 1=1 \(duplicateClause)
                    GROUP BY decade
                    HAVING track_count > 0
                    ORDER BY
                        CASE WHEN decade = 'Unknown Decade' THEN '9999' ELSE decade END DESC
                """

                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .decades) }
            }
        } catch {
            Logger.error("Failed to get decade filter items: \(error)")
            return []
        }
    }

    /// Get year filter items with counts
    func getYearFilterItems() -> [LibraryFilterItem] {
        do {
            return try dbQueue.read { db in
                let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
                let duplicateClause = hideDuplicates ? "AND is_duplicate = 0" : ""

                let sql = """
                    SELECT
                        year as name,
                        COUNT(*) as track_count
                    FROM tracks
                    WHERE year IS NOT NULL AND year != '' AND year != 'Unknown Year' \(duplicateClause)
                    GROUP BY year

                    UNION ALL

                    SELECT
                        'Unknown Year' as name,
                        COUNT(*) as track_count
                    FROM tracks
                    WHERE (year IS NULL OR year = '' OR year = 'Unknown Year') \(duplicateClause)
                    HAVING COUNT(*) > 0

                    ORDER BY name DESC
                """

                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in rowToFilterItem(row, filterType: .years) }
            }
        } catch {
            Logger.error("Failed to get year filter items: \(error)")
            return []
        }
    }
}
