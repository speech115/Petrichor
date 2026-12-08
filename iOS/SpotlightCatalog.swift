//
// SpotlightCatalog (iOS)
//
// What the Spotlight index should hold, read from the database: one
// fingerprint per entity (the sync compares it to the snapshot to decide what
// to reindex) and the CoreSpotlight items for the entities that changed.
// `SpotlightIndexer` owns the snapshot and the index; this file owns the
// queries and the item shapes.
//

import CoreSpotlight
import Foundation
import GRDB
import UniformTypeIdentifiers

/// One entity kind's diff of its current fingerprints against the snapshot.
struct SpotlightSyncPlan<Key: Hashable> {
    /// New or changed keys, sorted by their snapshot key string.
    let toIndex: [Key]
    /// Snapshot keys whose entity left the database: their index entries are stale.
    let stale: [String]

    init(current: [Key: String], snapshot: [String: String], keyString: (Key) -> String) {
        var toIndex: [Key] = []
        for (key, fingerprint) in current where snapshot[keyString(key)] != fingerprint {
            toIndex.append(key)
        }
        toIndex.sort { keyString($0) < keyString($1) }
        self.toIndex = toIndex

        // Keys that left the database: their index entries are stale. Build the
        // surviving key set once (O(n)) — a per-key linear scan of `current`
        // inside `filter` would be O(n·m) with a string alloc per comparison.
        let currentKeys = Set(current.keys.map(keyString))
        stale = snapshot.keys.filter { !currentKeys.contains($0) }
    }
}

enum SpotlightCatalog {
    // MARK: - Tracks

    /// id -> date_modified as stored in the database. The scan rewrites
    /// `date_modified` exactly for files that were added or changed, so it
    /// is the change detector for the incremental pass.
    static func trackFingerprints(in databaseManager: DatabaseManager) async throws -> [Int64: String] {
        try await databaseManager.dbQueue.read { db -> [Int64: String] in
            var result: [Int64: String] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT id, date_modified FROM tracks")
            result.reserveCapacity(rows.count)
            for row in rows {
                let id: Int64 = row["id"]
                let modified: Date? = row["date_modified"]
                result[id] = String(modified?.timeIntervalSince1970 ?? 0)
            }
            return result
        }
    }

    /// Sendable projection of the raw `SELECT` below, decoded inside the
    /// `dbQueue.read` closure so the read stays on the async `DatabaseReader`
    /// overload (see `trackItems`).
    private struct TrackRow: Sendable {
        let id: Int64
        let title: String
        let artist: String
        let album: String
        let albumThumbnail: Data?
        let trackArtwork: Data?
    }

    /// Build CoreSpotlight items for a batch of track ids: title, artist and
    /// album in the description, thumbnail from the album's `artwork_thumbnail`
    /// or - for the ~404 tracks whose only cover is `track_artwork_data` -
    /// from a freshly made thumbnail, never a full-size BLOB.
    static func trackItems(ids: [Int64], in databaseManager: DatabaseManager) async throws -> [CSSearchableItem] {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT
                t.id,
                t.title,
                t.artist,
                t.album,
                t.album_id,
                a.artwork_thumbnail AS album_thumbnail,
                CASE WHEN a.artwork_thumbnail IS NULL THEN t.track_artwork_data END AS track_artwork
            FROM tracks t
            LEFT JOIN albums a ON a.id = t.album_id
            WHERE t.id IN (\(placeholders))
            """
        // Decoded into a Sendable struct inside the closure: `Row` itself isn't
        // Sendable, and returning it directly makes the compiler fall back to
        // `read`'s synchronous overload, which turns the `await` above into a
        // silent no-op (and a warning).
        let rows: [TrackRow] = try await databaseManager.dbQueue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(ids)).map { row in
                TrackRow(
                    id: row["id"],
                    title: row["title"],
                    artist: row["artist"],
                    album: row["album"],
                    albumThumbnail: row["album_thumbnail"],
                    trackArtwork: row["track_artwork"]
                )
            }
        }

        return rows.map(makeTrackSearchableItem)
    }

    private static func makeTrackSearchableItem(_ row: TrackRow) -> CSSearchableItem {
        let attributeSet = CSSearchableItemAttributeSet(contentType: UTType.audio)
        attributeSet.title = row.title
        attributeSet.contentDescription = "\(row.artist) — \(row.album)"
        if let albumThumbnail = row.albumThumbnail {
            attributeSet.thumbnailData = albumThumbnail
        } else if let trackArtwork = row.trackArtwork,
                  let thumbnail = ImageUtils.makeThumbnail(from: trackArtwork) {
            attributeSet.thumbnailData = thumbnail
        }

        return CSSearchableItem(
            uniqueIdentifier: SpotlightDomain.identifier(domain: SpotlightDomain.track, value: String(row.id)),
            domainIdentifier: SpotlightDomain.track,
            attributeSet: attributeSet
        )
    }

    // MARK: - Albums

    /// The digests run on every launch, so they carry the thumbnail's byte
    /// count rather than the BLOB, and count tracks before joining: grouping
    /// the joined rows walked each cover's overflow pages once per track and
    /// took 1.7 s next to the first screens. Only changed rows fetch covers.
    struct ArtistDigest {
        let trackCount: Int
        let thumbnailSize: Int

        var fingerprint: String { "\(trackCount)|\(thumbnailSize)" }
    }

    struct AlbumDigest {
        let title: String
        let trackCount: Int
        let thumbnailSize: Int

        var fingerprint: String { "\(title)|\(trackCount)|\(thumbnailSize)" }
    }

    static func albumDigests(in databaseManager: DatabaseManager) async throws -> [Int64: AlbumDigest] {
        try await databaseManager.dbQueue.read { db -> [Int64: AlbumDigest] in
            let sql = """
                SELECT a.id, a.title, IFNULL(LENGTH(a.artwork_thumbnail), 0) AS thumbnailSize, counts.trackCount
                FROM (SELECT album_id, COUNT(*) AS trackCount FROM tracks WHERE album_id IS NOT NULL GROUP BY album_id) counts
                JOIN albums a ON a.id = counts.album_id
                """
            let rows = try Row.fetchAll(db, sql: sql)
            var result: [Int64: AlbumDigest] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                let id: Int64 = row["id"]
                result[id] = AlbumDigest(title: row["title"], trackCount: row["trackCount"] ?? 0, thumbnailSize: row["thumbnailSize"])
            }
            return result
        }
    }

    static func albumItems(
        ids: [Int64],
        digests current: [Int64: AlbumDigest],
        in databaseManager: DatabaseManager
    ) async throws -> [CSSearchableItem] {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let thumbnails = try await databaseManager.dbQueue.read { db -> [Int64: Data] in
            var result: [Int64: Data] = [:]
            let sql = "SELECT id, artwork_thumbnail FROM albums WHERE artwork_thumbnail IS NOT NULL AND id IN (\(placeholders))"
            for row in try Row.fetchAll(db, sql: sql, arguments: StatementArguments(ids)) {
                result[row["id"]] = row["artwork_thumbnail"]
            }
            return result
        }
        return ids.compactMap { id -> CSSearchableItem? in
            guard let digest = current[id] else { return nil }
            let attributeSet = CSSearchableItemAttributeSet()
            attributeSet.title = digest.title
            if let thumbnail = thumbnails[id] {
                attributeSet.thumbnailData = thumbnail
            }
            return CSSearchableItem(
                uniqueIdentifier: SpotlightDomain.identifier(domain: SpotlightDomain.album, value: String(id)),
                domainIdentifier: SpotlightDomain.album,
                attributeSet: attributeSet
            )
        }
    }

    // MARK: - Artists

    /// Artists have no stable database id at the seam the search results
    /// route through (the app's artist pages key on the name), so the
    /// identifier and the snapshot key are both the name.
    static func artistDigests(in databaseManager: DatabaseManager) async throws -> [String: ArtistDigest] {
        try await databaseManager.dbQueue.read { db -> [String: ArtistDigest] in
            let sql = """
                SELECT a.name, IFNULL(LENGTH(a.artwork_thumbnail), 0) AS thumbnailSize, counts.trackCount
                FROM (
                    SELECT ta.artist_id, COUNT(DISTINCT ta.track_id) AS trackCount
                    FROM track_artists ta
                    JOIN tracks t ON t.id = ta.track_id
                    WHERE ta.role = 'artist'
                    GROUP BY ta.artist_id
                ) counts
                JOIN artists a ON a.id = counts.artist_id
                """
            let rows = try Row.fetchAll(db, sql: sql)
            var result: [String: ArtistDigest] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                let name: String = row["name"]
                result[name] = ArtistDigest(trackCount: row["trackCount"] ?? 0, thumbnailSize: row["thumbnailSize"])
            }
            return result
        }
    }

    static func artistItems(
        names: [String],
        digests current: [String: ArtistDigest],
        in databaseManager: DatabaseManager
    ) async throws -> [CSSearchableItem] {
        let placeholders = Array(repeating: "?", count: names.count).joined(separator: ",")
        let thumbnails = try await databaseManager.dbQueue.read { db -> [String: Data] in
            var result: [String: Data] = [:]
            let sql = "SELECT name, artwork_thumbnail FROM artists WHERE artwork_thumbnail IS NOT NULL AND name IN (\(placeholders))"
            for row in try Row.fetchAll(db, sql: sql, arguments: StatementArguments(names)) {
                result[row["name"]] = row["artwork_thumbnail"]
            }
            return result
        }
        return names.compactMap { name -> CSSearchableItem? in
            guard current[name] != nil else { return nil }
            let attributeSet = CSSearchableItemAttributeSet()
            attributeSet.title = name
            if let thumbnail = thumbnails[name] {
                attributeSet.thumbnailData = thumbnail
            }
            return CSSearchableItem(
                uniqueIdentifier: SpotlightDomain.identifier(domain: SpotlightDomain.artist, value: name),
                domainIdentifier: SpotlightDomain.artist,
                attributeSet: attributeSet
            )
        }
    }
}
