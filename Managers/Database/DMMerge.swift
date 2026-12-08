//
// DatabaseManager extension: manual merging of duplicate artist entities.
// Album merging and candidates live in DMAlbumMerge.swift.
//
// Artists, album artists and composers share the `artists` table (distinguished by
// `track_artists.role`), so one engine covers all three. Merges are group-only:
// they rewrite normalized relationships and record an alias (old name to canonical)
// so a merge survives re-ingestion, without touching raw tag strings.
//

import Foundation
import GRDB

enum EntityMergeError: LocalizedError {
    case entityNotFound(String)

    var errorDescription: String? {
        switch self {
        case .entityNotFound(let name):
            return "Could not find the entity to merge: \(name)"
        }
    }
}

extension DatabaseManager {
    struct EntityMergeResult {
        let mergedCount: Int
        let canonicalName: String
    }

    // MARK: - Artist Merge (artists / album artists / composers)

    @discardableResult
    func mergeArtists(winnerName: String, loserNames: [String], newName: String?) async throws -> EntityMergeResult {
        try await dbQueue.write { db in
            try self.mergeArtists(winnerName: winnerName, loserNames: loserNames, newName: newName, in: db)
        }
    }

    @discardableResult
    func mergeArtists(winnerName: String, loserNames: [String], newName: String?, in db: Database) throws -> EntityMergeResult {
        guard let winner = try artistRow(named: winnerName, in: db), let winnerId = winner.id else {
            throw EntityMergeError.entityNotFound(winnerName)
        }

        let trimmedNew = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let renameTarget: String? = (trimmedNew?.isEmpty == false && trimmedNew != winner.name) ? trimmedNew : nil
        let newNormalized = renameTarget.map { ArtistParser.normalizeArtistName($0) }

        let (loserIds, loserAliases) = try collectLoserArtists(
            winner: winner,
            winnerId: winnerId,
            loserNames: loserNames,
            newNormalized: newNormalized,
            in: db
        )

        guard !loserIds.isEmpty || renameTarget != nil else {
            return EntityMergeResult(mergedCount: 0, canonicalName: winner.name)
        }

        if !loserIds.isEmpty {
            try mergeLoserArtists(loserIds: loserIds, loserAliases: loserAliases, into: winnerId, in: db)
        }
        if let renameTarget, let newNormalized {
            try renameMergedArtist(winner, winnerId: winnerId, to: renameTarget, normalized: newNormalized, in: db)
        }

        try updateArtistStats(in: db)
        return EntityMergeResult(mergedCount: loserIds.count, canonicalName: renameTarget ?? winner.name)
    }

    private func collectLoserArtists(
        winner: Artist,
        winnerId: Int64,
        loserNames: [String],
        newNormalized: String?,
        in db: Database
    ) throws -> (ids: [Int64], aliases: [(normalized: String, display: String)]) {
        let unknownPlaceholders: Set<String> = [
            LibraryFilterType.artists.unknownPlaceholder,
            LibraryFilterType.albumArtists.unknownPlaceholder,
            LibraryFilterType.composers.unknownPlaceholder
        ]
        var loserIds: [Int64] = []
        var loserAliases: [(normalized: String, display: String)] = []
        for name in loserNames where !unknownPlaceholders.contains(name) {
            guard let row = try artistRow(named: name, in: db), let id = row.id,
                  id != winnerId, !loserIds.contains(id) else { continue }
            loserIds.append(id)
            loserAliases.append((row.normalizedName, row.name))
        }

        // Renaming into an existing artist would violate the unique normalized_name index, so fold it in.
        if let newNormalized, newNormalized != winner.normalizedName,
           let collide = try Artist.filter(Artist.Columns.normalizedName == newNormalized).fetchOne(db),
           let collideId = collide.id, collideId != winnerId, !loserIds.contains(collideId) {
            loserIds.append(collideId)
            loserAliases.append((collide.normalizedName, collide.name))
        }
        return (loserIds, loserAliases)
    }

    private func mergeLoserArtists(
        loserIds: [Int64],
        loserAliases: [(normalized: String, display: String)],
        into winnerId: Int64,
        in db: Database
    ) throws {
        let marks = databaseQuestionMarks(count: loserIds.count)
        let winnerThenLosers = StatementArguments([winnerId] + loserIds)

        // OR IGNORE sidesteps composite-PK collisions; the DELETE clears ignored loser rows.
        try db.execute(sql: "UPDATE OR IGNORE track_artists SET artist_id = ? WHERE artist_id IN (\(marks))", arguments: winnerThenLosers)
        try TrackArtist.filter(loserIds.contains(TrackArtist.Columns.artistId)).deleteAll(db)
        try db.execute(sql: "UPDATE OR IGNORE album_artists SET artist_id = ? WHERE artist_id IN (\(marks))", arguments: winnerThenLosers)
        try AlbumArtist.filter(loserIds.contains(AlbumArtist.Columns.artistId)).deleteAll(db)

        try Self.carryOverArtistMetadata(winnerId: winnerId, loserIds: loserIds, in: db)
        try ArtistAlias
            .filter(loserIds.contains(ArtistAlias.Columns.canonicalArtistId))
            .updateAll(db, ArtistAlias.Columns.canonicalArtistId.set(to: winnerId))
        for alias in loserAliases {
            try ArtistAlias(normalizedAlias: alias.normalized, displayName: alias.display, canonicalArtistId: winnerId).insert(db)
        }
        try Artist.filter(loserIds.contains(Artist.Columns.id)).deleteAll(db)
    }

    private func renameMergedArtist(
        _ winner: Artist,
        winnerId: Int64,
        to renameTarget: String,
        normalized newNormalized: String,
        in db: Database
    ) throws {
        if newNormalized != winner.normalizedName {
            // Keep the winner's old name resolvable on future ingests.
            try ArtistAlias(normalizedAlias: winner.normalizedName, displayName: winner.name, canonicalArtistId: winnerId).insert(db)
            try ArtistAlias.filter(ArtistAlias.Columns.normalizedAlias == newNormalized).deleteAll(db)
        }
        try Artist.filter(Artist.Columns.id == winnerId).updateAll(
            db,
            Artist.Columns.name.set(to: renameTarget),
            Artist.Columns.normalizedName.set(to: newNormalized),
            Artist.Columns.sortName.set(to: renameTarget),
            Artist.Columns.updatedAt.set(to: Date())
        )
    }

    // MARK: - Re-keying (v19)

    /// Recomputes every stored artist key with `ArtistParser.normalizeArtistName`.
    /// Artists whose keys coincide fold into the row with the most tracks.
    static func renormalizeArtistNames(in db: Database) throws -> Int {
        let (rekeyed, folded) = try collectArtistRenormalizations(in: db)
        for (loser, winner) in folded {
            try foldRenormalizedArtist(loser: loser, into: winner, in: db)
        }
        // Two passes through a placeholder so swapped keys never collide mid-update.
        for (id, _) in rekeyed {
            try db.execute(sql: "UPDATE artists SET normalized_name = ? WHERE id = ?", arguments: ["\u{1}v19-\(id)", id])
        }
        for (id, key) in rekeyed {
            try db.execute(sql: "UPDATE artists SET normalized_name = ? WHERE id = ?", arguments: [key, id])
        }
        try renormalizeArtistAliases(in: db)
        if !folded.isEmpty {
            try refreshRenormalizedArtistStats(in: db)
        }
        return folded.count
    }

    private static func collectArtistRenormalizations(
        in db: Database
    ) throws -> (rekeyed: [(id: Int64, key: String)], folded: [(loser: Int64, winner: Int64)]) {
        let rows = try Row.fetchAll(db, sql: "SELECT id, name, normalized_name FROM artists ORDER BY total_tracks DESC, id")
        var winnerByKey: [String: Int64] = [:]
        var rekeyed: [(id: Int64, key: String)] = []
        var folded: [(loser: Int64, winner: Int64)] = []
        for row in rows {
            let id: Int64 = row["id"]
            let key = ArtistParser.normalizeArtistName(row["name"])
            if let winner = winnerByKey[key] {
                folded.append((id, winner))
                continue
            }
            winnerByKey[key] = id
            if key != (row["normalized_name"] as String) {
                rekeyed.append((id, key))
            }
        }
        return (rekeyed, folded)
    }

    private static func foldRenormalizedArtist(loser: Int64, into winner: Int64, in db: Database) throws {
        let arguments: StatementArguments = [winner, loser]
        try db.execute(sql: "UPDATE OR IGNORE track_artists SET artist_id = ? WHERE artist_id = ?", arguments: arguments)
        try db.execute(sql: "DELETE FROM track_artists WHERE artist_id = ?", arguments: [loser])
        try db.execute(sql: "UPDATE OR IGNORE album_artists SET artist_id = ? WHERE artist_id = ?", arguments: arguments)
        try db.execute(sql: "DELETE FROM album_artists WHERE artist_id = ?", arguments: [loser])
        try carryOverArtistMetadata(winnerId: winner, loserIds: [loser], in: db)
        try db.execute(sql: "UPDATE artist_aliases SET canonical_artist_id = ? WHERE canonical_artist_id = ?", arguments: arguments)
        try db.execute(sql: "DELETE FROM artists WHERE id = ?", arguments: [loser])
    }

    private static func refreshRenormalizedArtistStats(in db: Database) throws {
        try db.execute(sql: """
            UPDATE artists
            SET total_tracks = (
                    SELECT COUNT(DISTINCT ta.track_id)
                    FROM track_artists ta
                    JOIN tracks t ON t.id = ta.track_id
                    WHERE ta.artist_id = artists.id
                      AND ta.role = 'artist'
                      AND t.is_duplicate = 0
                ),
                total_albums = (
                    SELECT COUNT(DISTINCT album_id)
                    FROM album_artists
                    WHERE artist_id = artists.id
                )
            """)
    }

    /// Alias keys are the normalized display name; two aliases landing on one
    /// key keep the first (by key, then display name).
    private static func renormalizeArtistAliases(in db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT normalized_alias, display_name FROM artist_aliases ORDER BY normalized_alias, display_name")
        var taken: Set<String> = []
        var rekeyed: [(old: String, key: String)] = []
        var dropped: [String] = []
        for row in rows {
            let old: String = row["normalized_alias"]
            let key = ArtistParser.normalizeArtistName(row["display_name"])
            if taken.insert(key).inserted {
                if key != old { rekeyed.append((old, key)) }
            } else {
                dropped.append(old)
            }
        }
        for old in dropped {
            try db.execute(sql: "DELETE FROM artist_aliases WHERE normalized_alias = ?", arguments: [old])
        }
        for (index, entry) in rekeyed.enumerated() {
            try db.execute(
                sql: "UPDATE artist_aliases SET normalized_alias = ? WHERE normalized_alias = ?",
                arguments: ["\u{1}v19-\(index)", entry.old]
            )
        }
        for (index, entry) in rekeyed.enumerated() {
            try db.execute(
                sql: "UPDATE artist_aliases SET normalized_alias = ? WHERE normalized_alias = ?",
                arguments: [entry.key, "\u{1}v19-\(index)"]
            )
        }
    }

    // MARK: - Helpers

    /// Resolve an artist by display name or normalized name (mirrors the ingestion lookup).
    private func artistRow(named name: String, in db: Database) throws -> Artist? {
        let normalized = ArtistParser.normalizeArtistName(name)
        return try Artist
            .filter((Artist.Columns.name == name) || (Artist.Columns.normalizedName == normalized))
            .fetchOne(db)
    }

    private static func carryOverArtistMetadata(winnerId: Int64, loserIds: [Int64], in db: Database) throws {
        guard let winner = try Artist.fetchOne(db, key: winnerId) else { return }
        let losers = try Artist.filter(loserIds.contains(Artist.Columns.id)).fetchAll(db)

        var changed = false
        if winner.artworkData == nil, let donor = losers.first(where: { $0.artworkData != nil }),
           let donorArtwork = donor.artworkData {
            winner.artworkData = donorArtwork
            winner.artworkThumbnail = donor.artworkThumbnail
                ?? ImageUtils.makeThumbnail(from: donorArtwork, source: "artist: \(winner.name)")
            changed = true
        }
        if winner.imageUrl == nil, let donor = losers.first(where: { $0.imageUrl != nil }) {
            winner.imageUrl = donor.imageUrl
            winner.imageSource = donor.imageSource
            winner.imageUpdatedAt = donor.imageUpdatedAt
            changed = true
        }
        if winner.bio == nil, let donor = losers.first(where: { $0.bio != nil }) {
            winner.bio = donor.bio
            winner.bioSource = donor.bioSource
            winner.bioUpdatedAt = donor.bioUpdatedAt
            changed = true
        }
        if changed { try winner.update(db) }
    }
}
