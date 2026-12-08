//
// DatabaseManager extension: manual album merging and merge candidate lookup.
//

import Foundation
import GRDB

extension DatabaseManager {
    @discardableResult
    func mergeAlbums(winnerId: Int64, loserIds: [Int64], newTitle: String?) async throws -> EntityMergeResult {
        try await dbQueue.write { db in
            try self.mergeAlbums(winnerId: winnerId, loserIds: loserIds, newTitle: newTitle, in: db)
        }
    }

    @discardableResult
    func mergeAlbums(winnerId: Int64, loserIds rawLoserIds: [Int64], newTitle: String?, in db: Database) throws -> EntityMergeResult {
        guard let winner = try Album.fetchOne(db, key: winnerId) else {
            throw EntityMergeError.entityNotFound("album #\(winnerId)")
        }

        let loserIds = Array(Set(rawLoserIds.filter { $0 != winnerId }))
        let trimmed = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let renameTarget: String? = (trimmed?.isEmpty == false && trimmed != winner.title) ? trimmed : nil
        let canonicalTitle = renameTarget ?? winner.title

        guard !loserIds.isEmpty || renameTarget != nil else {
            return EntityMergeResult(mergedCount: 0, canonicalName: winner.title)
        }

        if !loserIds.isEmpty {
            try mergeLoserAlbums(loserIds: loserIds, into: winner, winnerId: winnerId, in: db)
        }

        // Unify tracks.album so the string-based Library sidebar groups them together.
        try Track.filter(Track.Columns.albumId == winnerId).updateAll(db, Track.Columns.album.set(to: canonicalTitle))
        if let renameTarget {
            try renameMergedAlbum(winner, winnerId: winnerId, to: renameTarget, in: db)
        }

        try updateAlbumStats(in: db)
        return EntityMergeResult(mergedCount: loserIds.count, canonicalName: canonicalTitle)
    }

    private func mergeLoserAlbums(loserIds: [Int64], into winner: Album, winnerId: Int64, in db: Database) throws {
        // Capture alias keys before deletes remove the album_artists rows they read.
        let losers = try Album.filter(loserIds.contains(Album.Columns.id)).fetchAll(db)
        var loserAliasKeys: [(key: String, title: String)] = []
        for loser in losers {
            guard let id = loser.id else { continue }
            let normalizedArtist = try albumPrimaryArtistNormalized(albumId: id, in: db)
            loserAliasKeys.append((ScanLookupCache.albumKey(loser.normalizedTitle, normalizedArtist), loser.title))
        }

        let marks = databaseQuestionMarks(count: loserIds.count)
        let winnerThenLosers = StatementArguments([winnerId] + loserIds)

        try Track.filter(loserIds.contains(Track.Columns.albumId)).updateAll(db, Track.Columns.albumId.set(to: winnerId))
        // OR IGNORE sidesteps composite-PK collisions; the DELETE clears ignored loser rows.
        try db.execute(sql: "UPDATE OR IGNORE album_artists SET album_id = ? WHERE album_id IN (\(marks))", arguments: winnerThenLosers)
        try AlbumArtist.filter(loserIds.contains(AlbumArtist.Columns.albumId)).deleteAll(db)

        if winner.artworkData == nil, let donor = losers.first(where: { $0.artworkData != nil }),
           let donorArtwork = donor.artworkData {
            winner.artworkData = donorArtwork
            winner.artworkThumbnail = donor.artworkThumbnail
                ?? ImageUtils.makeThumbnail(from: donorArtwork, source: "album: \(winner.title)")
            try winner.update(db)
        }

        try AlbumAlias
            .filter(loserIds.contains(AlbumAlias.Columns.canonicalAlbumId))
            .updateAll(db, AlbumAlias.Columns.canonicalAlbumId.set(to: winnerId))
        for alias in loserAliasKeys {
            try writeAlbumAlias(key: alias.key, displayTitle: alias.title, canonicalId: winnerId, in: db)
        }
        try Album.filter(loserIds.contains(Album.Columns.id)).deleteAll(db)
    }

    private func renameMergedAlbum(_ winner: Album, winnerId: Int64, to renameTarget: String, in db: Database) throws {
        let newNormalized = Album.normalizeTitle(renameTarget)
        let oldArtist = try albumPrimaryArtistNormalized(albumId: winnerId, in: db)
        try writeAlbumAlias(
            key: ScanLookupCache.albumKey(winner.normalizedTitle, oldArtist),
            displayTitle: winner.title,
            canonicalId: winnerId,
            in: db
        )
        try AlbumAlias
            .filter(AlbumAlias.Columns.normalizedKey == ScanLookupCache.albumKey(newNormalized, oldArtist))
            .deleteAll(db)
        try Album.filter(Album.Columns.id == winnerId).updateAll(
            db,
            Album.Columns.title.set(to: renameTarget),
            Album.Columns.normalizedTitle.set(to: newNormalized),
            Album.Columns.sortTitle.set(to: renameTarget),
            Album.Columns.updatedAt.set(to: Date())
        )
    }

    private func albumPrimaryArtistNormalized(albumId: Int64, in db: Database) throws -> String? {
        let sql = """
            SELECT artists.normalized_name AS n
            FROM album_artists
            JOIN artists ON artists.id = album_artists.artist_id
            WHERE album_artists.album_id = ? AND album_artists.role = 'primary'
            ORDER BY album_artists.position
            LIMIT 1
            """
        return try Row.fetchOne(db, sql: sql, arguments: [albumId])?["n"]
    }

    private func writeAlbumAlias(key: String, displayTitle: String, canonicalId: Int64, in db: Database) throws {
        try AlbumAlias(normalizedKey: key, displayTitle: displayTitle, canonicalAlbumId: canonicalId).insert(db)
    }

    // MARK: - Merge Candidates

    /// A selectable album in the merge sheet. Albums must be identified by id since titles
    /// are not unique, unlike artist-type entities keyed by their unique name.
    struct AlbumMergeCandidate: Identifiable {
        let id: Int64
        let title: String
        let artistName: String?
        let trackCount: Int
    }

    func getAlbumMergeCandidates() -> [AlbumMergeCandidate] {
        do {
            return try dbQueue.read { db in
                // Raw SQL: the primary-album-artist correlated subquery mirrors getAlbumEntities.
                let sql = """
                    SELECT
                        albums.id AS id, albums.title AS title, albums.total_tracks AS track_count,
                        (SELECT artists.name FROM album_artists
                         JOIN artists ON artists.id = album_artists.artist_id
                         WHERE album_artists.album_id = albums.id AND album_artists.role = 'primary'
                         ORDER BY album_artists.position LIMIT 1) AS artist_name
                    FROM albums
                    WHERE albums.total_tracks > 0
                    ORDER BY albums.sort_title COLLATE NOCASE
                    """
                return try Row.fetchAll(db, sql: sql).compactMap { row in
                    guard let id = row["id"] as Int64? else { return nil }
                    return AlbumMergeCandidate(
                        id: id,
                        title: row["title"] as String? ?? "",
                        artistName: row["artist_name"] as String?,
                        trackCount: (row["track_count"] as Int?) ?? 0
                    )
                }
            }
        } catch {
            Logger.error("Failed to get album merge candidates: \(error)")
            return []
        }
    }
}
