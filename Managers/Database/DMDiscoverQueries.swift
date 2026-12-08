import Foundation
import GRDB

extension DatabaseManager {
    /// Selects a diverse V3 Discover rotation (80% unplayed + 20% forgotten gems,
    /// capped to 1 track per primary artist and album with cross-device cooldown).
    func getDiscoverTracks(
        limit: Int = 50,
        excluding previousIds: [Int64] = [],
        populateArtwork: Bool = true,
        now: Date = Date(),
        seed: UInt64? = nil
    ) -> [Track] {
        do {
            return try dbQueue.read { db in
                let candidates = try fetchDiscoverCandidates(in: db)
                let selectedIds = DiscoverSelector.select(
                    from: candidates,
                    limit: limit,
                    excluding: Set(previousIds),
                    now: now,
                    seed: seed
                )
                guard !selectedIds.isEmpty else { return [] }
                return try fetchOrderedTracks(ids: selectedIds, populateArtwork: populateArtwork, in: db)
            }
        } catch {
            Logger.error("Failed to get discover tracks: \(error)")
            return []
        }
    }

    private func fetchDiscoverCandidates(in db: Database) throws -> [DiscoverCandidate] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.id, t.artist, t.album, t.path, t.play_count, t.is_favorite,
                       t.is_duplicate, t.last_played_date, e.heard_at, e.last_shown_at
                FROM tracks t
                LEFT JOIN discover_exposure e ON e.track_id = t.id
                WHERE t.is_duplicate = 0 AND t.is_favorite = 0
                """
        )
        return rows.map { row in
            let albumRaw: String = row["album"] ?? ""
            let albumKey = (albumRaw.isEmpty || albumRaw == "Unknown Album")
                ? nil
                : albumRaw.precomposedStringWithCanonicalMapping.lowercased()
            let storedPath: String = row["path"] ?? ""
            let folderKey = (storedPath as NSString).deletingLastPathComponent
            return DiscoverCandidate(
                trackId: row["id"],
                primaryArtistKey: DiscoverSelector.primaryArtistKey(from: row["artist"] ?? ""),
                albumKey: albumKey,
                folderKey: folderKey,
                playCount: row["play_count"] ?? 0,
                isFavorite: row["is_favorite"] ?? false,
                isDuplicate: row["is_duplicate"] ?? false,
                lastPlayedDate: row["last_played_date"],
                discoverHeardAt: row["heard_at"],
                discoverLastShownAt: row["last_shown_at"]
            )
        }
    }

    private func fetchOrderedTracks(ids selectedIds: [Int64], populateArtwork: Bool, in db: Database) throws -> [Track] {
        var tracks = try Track.filter(selectedIds.contains(Track.Columns.trackId)).fetchAll(db)
        let positionByID = Dictionary(uniqueKeysWithValues: selectedIds.enumerated().map { ($1, $0) })
        tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }

        if populateArtwork {
            try populateAlbumArtworkForTracks(&tracks, db: db)
        }
        return tracks
    }

    /// Loads a saved Discover rotation in its original draw order while evicting
    /// tracks that were favorited, played, or heard (including via peer journal)
    /// after `drawnAt`.
    func getActiveDiscoverTracks(
        byIds trackIds: [Int64],
        drawnAt: Date?,
        populateArtwork: Bool = true
    ) -> [Track] {
        guard !trackIds.isEmpty else { return [] }
        do {
            return try dbQueue.read { db in
                let heardByID = try fetchHeardDates(for: trackIds, in: db)
                var tracks = try Track
                    .filter(trackIds.contains(Track.Columns.trackId))
                    .filter(Track.Columns.isDuplicate == false)
                    .filter(Track.Columns.isFavorite == false)
                    .fetchAll(db)

                tracks = filterActiveDiscoverTracks(tracks, drawnAt: drawnAt, heardByID: heardByID)
                let positionByID = Dictionary(uniqueKeysWithValues: trackIds.enumerated().map { ($1, $0) })
                tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }

                if populateArtwork {
                    try populateAlbumArtworkForTracks(&tracks, db: db)
                }
                return tracks
            }
        } catch {
            Logger.error("Failed to load active discover tracks: \(error)")
            return []
        }
    }

    private func fetchHeardDates(for trackIds: [Int64], in db: Database) throws -> [Int64: Date] {
        let placeholders = trackIds.map { _ in "?" }.joined(separator: ",")
        let heardRows = try Row.fetchAll(
            db,
            sql: "SELECT track_id, heard_at FROM discover_exposure WHERE track_id IN (\(placeholders))",
            arguments: StatementArguments(trackIds)
        )
        return heardRows.reduce(into: [:]) { dict, row in
            if let id: Int64 = row["track_id"], let heard: Date = row["heard_at"] {
                dict[id] = heard
            }
        }
    }

    private func filterActiveDiscoverTracks(
        _ tracks: [Track],
        drawnAt: Date?,
        heardByID: [Int64: Date]
    ) -> [Track] {
        guard let drawnAt else { return tracks }
        return tracks.filter { track in
            if let lastPlayed = track.lastPlayedDate, lastPlayed > drawnAt { return false }
            if let tid = track.trackId, let heard = heardByID[tid], heard > drawnAt { return false }
            return true
        }
    }

    /// Stamps `discover_exposure.last_shown_at` for a newly drawn rotation.
    func recordDiscoverShown(trackIds: [Int64], at date: Date = Date()) {
        guard !trackIds.isEmpty else { return }
        do {
            try dbQueue.write { db in
                for trackId in trackIds {
                    try db.execute(
                        sql: """
                            INSERT INTO discover_exposure (track_id, last_shown_at)
                            VALUES (?, ?)
                            ON CONFLICT(track_id) DO UPDATE SET
                                last_shown_at = CASE
                                    WHEN discover_exposure.last_shown_at IS NULL THEN excluded.last_shown_at
                                    ELSE MAX(discover_exposure.last_shown_at, excluded.last_shown_at)
                                END
                            """,
                        arguments: [trackId, date]
                    )
                }
            }
        } catch {
            Logger.error("Failed to record discover shown: \(error)")
        }
    }

    /// Stamps `discover_exposure.heard_at` when a track starts playing (including skips).
    func recordDiscoverHeard(trackId: Int64, at date: Date = Date()) {
        do {
            try dbQueue.write { db in
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM tracks WHERE id = ?)", arguments: [trackId]) == true else {
                    return
                }
                try db.execute(
                    sql: """
                        INSERT INTO discover_exposure (track_id, heard_at)
                        VALUES (?, ?)
                        ON CONFLICT(track_id) DO UPDATE SET
                            heard_at = CASE
                                WHEN discover_exposure.heard_at IS NULL THEN excluded.heard_at
                                ELSE MAX(discover_exposure.heard_at, excluded.heard_at)
                            END
                        """,
                    arguments: [trackId, date]
                )
            }
        } catch {
            Logger.error("Failed to record discover heard: \(error)")
        }
    }

    /// Get tracks by IDs (for loading saved discover tracks)
    func getTracks(byIds trackIds: [Int64]) -> [Track] {
        do {
            return try dbQueue.read { db in
                try Track.filter(trackIds.contains(Track.Columns.trackId)).fetchAll(db)
            }
        } catch {
            Logger.error("Failed to get tracks by IDs: \(error)")
            return []
        }
    }

    /// Get tracks by IDs with their album artwork populated, in a single read.
    func getTracksWithArtwork(byIds trackIds: [Int64]) -> [Track] {
        do {
            return try dbQueue.read { db in
                var tracks = try Track.filter(trackIds.contains(Track.Columns.trackId)).fetchAll(db)
                try self.populateAlbumArtworkForTracks(&tracks, db: db)

                let positionByID = Dictionary(uniqueKeysWithValues: trackIds.enumerated().map { ($1, $0) })
                tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }
                return tracks
            }
        } catch {
            Logger.error("Failed to get tracks with artwork by IDs: \(error)")
            return []
        }
    }
}
