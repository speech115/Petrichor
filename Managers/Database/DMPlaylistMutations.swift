import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Incremental Track Mutations

    /// Append tracks that aren't already present, preserving existing rows and their order.
    /// Unlike savePlaylistAsync this never deletes existing associations, so it is safe to
    /// call even when the in-memory track list is partially loaded. Returns how many were
    /// actually inserted.
    @discardableResult
    func appendTracksToPlaylist(playlistId: UUID, tracks: [Track]) async throws -> Int {
        try await dbQueue.write { db in
            let pid = playlistId.uuidString

            var seen = try PlaylistTrack
                .select(PlaylistTrack.Columns.trackId, as: Int64.self)
                .filter(PlaylistTrack.Columns.playlistId == pid)
                .fetchSet(db)

            let maxPosition = try Int.fetchOne(
                db,
                PlaylistTrack
                    .select(max(PlaylistTrack.Columns.position))
                    .filter(PlaylistTrack.Columns.playlistId == pid)
            ) ?? -1

            let now = Date()
            var rows: [PlaylistTrack] = []
            for track in tracks {
                guard let trackId = track.trackId, seen.insert(trackId).inserted else { continue }
                rows.append(PlaylistTrack(
                    playlistId: pid,
                    trackId: trackId,
                    position: maxPosition + 1 + rows.count,
                    // Stagger so the appended order is preserved under a "date added" sort.
                    dateAdded: now.addingTimeInterval(TimeInterval(rows.count))
                ))
            }

            if !rows.isEmpty {
                try PlaylistTrack.insertMany(rows, db: db)
                try self.touchPlaylistModified(pid, db: db, date: now)
            }
            return rows.count
        }
    }

    /// Remove the given tracks and renumber the remaining positions, in a single write.
    func removeTracksFromPlaylist(playlistId: UUID, trackIds: [Int64]) async throws {
        guard !trackIds.isEmpty else { return }
        try await dbQueue.write { db in
            let pid = playlistId.uuidString
            let idSet = Set(trackIds)

            try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == pid)
                .filter(idSet.contains(PlaylistTrack.Columns.trackId))
                .deleteAll(db)

            try self.renumberPlaylistPositions(pid, db: db)
            try self.touchPlaylistModified(pid, db: db, date: Date())
        }
    }

    /// Set the explicit order of a playlist's tracks by updating positions only, in a single
    /// write. Avoids the delete-all-then-reinsert-all cost of savePlaylistAsync and preserves
    /// each row's dateAdded.
    func setPlaylistTrackOrder(playlistId: UUID, orderedTrackIds: [Int64]) async throws {
        try await dbQueue.write { db in
            let pid = playlistId.uuidString

            let currentPositions = try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == pid)
                .fetchAll(db)
                .reduce(into: [Int64: Int]()) { dict, row in dict[row.trackId] = row.position }

            for (index, trackId) in orderedTrackIds.enumerated() where currentPositions[trackId] != index {
                try db.execute(
                    sql: "UPDATE playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?",
                    arguments: [index, pid, trackId]
                )
            }

            try self.touchPlaylistModified(pid, db: db, date: Date())
        }
    }

    /// Renumber a playlist's positions to a contiguous 0-based sequence in current order.
    /// Only rows whose position actually changes are updated.
    private func renumberPlaylistPositions(_ playlistId: String, db: Database) throws {
        let remaining = try PlaylistTrack
            .filter(PlaylistTrack.Columns.playlistId == playlistId)
            .order(PlaylistTrack.Columns.position)
            .fetchAll(db)

        for (index, playlistTrack) in remaining.enumerated() where playlistTrack.position != index {
            try db.execute(
                sql: "UPDATE playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?",
                arguments: [index, playlistId, playlistTrack.trackId]
            )
        }
    }

    /// Bump a playlist's date_modified without rewriting its track associations.
    private func touchPlaylistModified(_ playlistId: String, db: Database, date: Date) throws {
        try db.execute(
            sql: "UPDATE playlists SET date_modified = ? WHERE id = ?",
            arguments: [date, playlistId]
        )
    }

    func deletePlaylist(_ playlistId: UUID) async throws {
        try await dbQueue.write { db in
            if let playlist = try Playlist
                .filter(Playlist.Columns.id == playlistId.uuidString)
                .fetchOne(db) {
                try playlist.delete(db)
            }
        }
    }

    /// Add a single track to a playlist without rebuilding entire playlist
    func addTrackToPlaylist(playlistId: UUID, track: Track) async -> Bool {
        guard let trackId = track.trackId else {
            Logger.error("Cannot add track - no database ID")
            return false
        }

        do {
            try await dbQueue.write { db in
                let maxPosition = try PlaylistTrack
                    .filter(PlaylistTrack.Columns.playlistId == playlistId.uuidString)
                    .select(max(PlaylistTrack.Columns.position))
                    .fetchOne(db) ?? -1

                let playlistTrack = PlaylistTrack(
                    playlistId: playlistId.uuidString,
                    trackId: trackId,
                    position: maxPosition + 1,
                    dateAdded: Date()
                )

                try playlistTrack.insert(db)
                Logger.info("Added single track to playlist")
            }
            return true
        } catch {
            Logger.error("Failed to add track to playlist: \(error)")
            return false
        }
    }
}
