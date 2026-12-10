//
// DatabaseManager class extension
//
// This extension contains all the methods for managing playlists in the Playlist tab view.
//

import Foundation
import GRDB

extension DatabaseManager {
    func savePlaylistAsync(_ playlist: Playlist) async throws {
        try await dbQueue.write { db in
            try playlist.save(db)

            let existingDateAdded: [Int64: Date] = try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == playlist.id.uuidString)
                .fetchAll(db)
                .reduce(into: [:]) { $0[$1.trackId] = $1.dateAdded }

            try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == playlist.id.uuidString)
                .deleteAll(db)
            Logger.info("Deleted \(db.changesCount) existing track associations")

            guard playlist.type == .regular, !playlist.tracks.isEmpty else { return }
            Logger.info("Saving \(playlist.tracks.count) tracks for playlist '\(playlist.name)'")
            let playlistTracks = buildPlaylistTrackRows(for: playlist, existingDateAdded: existingDateAdded)
            if !playlistTracks.isEmpty {
                try PlaylistTrack.insertMany(playlistTracks, db: db)
                Logger.info("Batch inserted \(playlistTracks.count) tracks to playlist")
            }
        }
    }

    private func buildPlaylistTrackRows(for playlist: Playlist, existingDateAdded: [Int64: Date]) -> [PlaylistTrack] {
        let now = Date()
        var seenTrackIds = Set<Int64>()
        return playlist.tracks.enumerated().compactMap { index, track -> PlaylistTrack? in
            guard let trackId = track.trackId else {
                Logger.warning("Track '\(track.title)' has no database ID, skipping")
                return nil
            }
            guard seenTrackIds.insert(trackId).inserted else {
                Logger.info("Skipping duplicate trackId \(trackId) in playlist '\(playlist.name)'")
                return nil
            }
            // Use existing dateAdded if available, otherwise stagger timestamps to preserve order
            let dateAdded = existingDateAdded[trackId] ?? now.addingTimeInterval(TimeInterval(index))
            return PlaylistTrack(
                playlistId: playlist.id.uuidString,
                trackId: trackId,
                position: index,
                dateAdded: dateAdded
            )
        }
    }

    /// Persist a frozen snapshot of tracks for a smart playlist into `playlist_tracks`.
    func saveSmartPlaylistSnapshot(playlistId: UUID, tracks: [Track]) async throws {
        try await dbQueue.write { db in
            try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == playlistId.uuidString)
                .deleteAll(db)

            let now = Date()
            var seenTrackIds = Set<Int64>()
            let playlistTracks = tracks.enumerated().compactMap { index, track -> PlaylistTrack? in
                guard let trackId = track.trackId, seenTrackIds.insert(trackId).inserted else { return nil }
                return PlaylistTrack(
                    playlistId: playlistId.uuidString,
                    trackId: trackId,
                    position: index,
                    dateAdded: now.addingTimeInterval(TimeInterval(index))
                )
            }

            if !playlistTracks.isEmpty {
                try PlaylistTrack.insertMany(playlistTracks, db: db)
            }
            Logger.info("Saved frozen smart playlist snapshot with \(playlistTracks.count) tracks")
        }
    }

    /// Update playlist metadata (name, dateModified)
    func updatePlaylistMetadata(_ playlist: Playlist) async throws {
        try await dbQueue.write { db in
            try playlist.update(db, columns: [Playlist.Columns.name, Playlist.Columns.dateModified])
        }
    }

    /// Count smart playlists in one read transaction.
    func getSmartPlaylistTrackCounts(_ playlists: [Playlist]) async -> [UUID: Int] {
        let smart = playlists.filter { $0.type == .smart && $0.smartCriteria != nil }
        guard !smart.isEmpty else { return [:] }

        do {
            return try await dbQueue.read { db in
                var counts: [UUID: Int] = [:]
                for playlist in smart {
                    guard let criteria = playlist.smartCriteria else { continue }
                    counts[playlist.id] = try self.countSmartPlaylistTracks(criteria, db: db)
                }
                return counts
            }
        } catch {
            Logger.error("Failed to batch smart playlist counts: \(error)")
            return [:]
        }
    }

    /// Load all playlists from the database
    func loadAllPlaylists() -> [Playlist] {
        do {
            return try dbQueue.read { db in
                var playlists = try Playlist.order(Playlist.Columns.sortOrder).fetchAll(db)
                let countsByPlaylistId = try fetchPlaylistTrackCounts(db: db)

                for index in playlists.indices {
                    playlists[index].trackCount = countsByPlaylistId[playlists[index].id.uuidString] ?? 0
                    playlists[index].tracks = []
                }
                return playlists
            }
        } catch {
            Logger.error("Failed to load playlists: \(error)")
            return []
        }
    }

    private func fetchPlaylistTrackCounts(db: Database) throws -> [String: Int] {
        let sql = """
            SELECT playlist_id, COUNT(track_id) as track_count
            FROM playlist_tracks
            GROUP BY playlist_id
        """
        var counts: [String: Int] = [:]
        for row in try Row.fetchAll(db, sql: sql) {
            let playlistId: String = row["playlist_id"]
            let trackCount: Int = row["track_count"]
            counts[playlistId] = trackCount
        }
        return counts
    }

    /// Update the sort order of playlists
    func updatePlaylistsOrder(_ playlists: [Playlist]) async throws {
        try await dbQueue.write { db in
            for (index, playlist) in playlists.enumerated() {
                var updated = playlist
                updated.sortOrder = index
                try updated.update(db)
            }
        }
    }

    /// Load tracks for a specific playlist on demand
    func loadTracksForPlaylist(_ playlistId: UUID, populateArtwork: Bool = true) -> [Track] {
        do {
            return try dbQueue.read { db in
                let columns = Track.lightweightSelection.map { "tracks.\($0.name)" }.joined(separator: ", ")
                let sql = """
                    SELECT \(columns), tracks.duplicate_group_id,
                           playlist_tracks.date_added AS playlist_date_added
                    FROM playlist_tracks
                    JOIN tracks ON tracks.id = playlist_tracks.track_id
                    WHERE playlist_tracks.playlist_id = ?
                    ORDER BY playlist_tracks.position
                    """
                // Cursor rows resolve columns by cached statement index instead of linear scan.
                let rows = try Row.fetchCursor(db, sql: sql, arguments: [playlistId.uuidString])
                var tracks = try decodeDeduplicatedPlaylistTracks(from: rows)

                if populateArtwork {
                    try populateAlbumArtworkForTracks(&tracks, db: db)
                }
                return tracks
            }
        } catch {
            Logger.error("Failed to load tracks for playlist \(playlistId): \(error)")
            return []
        }
    }

    private func decodeDeduplicatedPlaylistTracks(from rows: RowCursor) throws -> [Track] {
        var tracks: [Track] = []
        // Collapse repeated appearances of the same audio file across folders in one playlist.
        var seenGroups = Set<String>()
        while let row = try rows.next() {
            if let group = row["duplicate_group_id"] as String?,
               !seenGroups.insert(group).inserted {
                continue
            }
            var track = try Track(row: row)
            track.dateAdded = row["playlist_date_added"]
            tracks.append(track)
        }
        return tracks
    }

    /// Membership without decoding track metadata or artwork for unopened playlists.
    func loadPlaylistTrackIDs(_ playlistID: UUID) -> Set<Int64> {
        do {
            return try dbQueue.read { db in
                Set(
                    try Int64.fetchAll(
                        db,
                        sql: "SELECT track_id FROM playlist_tracks WHERE playlist_id = ?",
                        arguments: [playlistID.uuidString]
                    )
                )
            }
        } catch {
            Logger.error("Failed to load playlist membership: \(error)")
            return []
        }
    }

    /// First `limit` tracks of a playlist with album thumbnails, for Home card previews.
    func getPlaylistPreviewTracks(_ playlist: Playlist, limit: Int = 4) -> [Track] {
        do {
            var tracks = playlist.type == .smart
                ? getTracksForSmartPlaylistSync(playlist, populateArtwork: false, limitOverride: limit)
                : try fetchRegularPlaylistPreviewTracks(playlist.id, limit: limit)
            tracks = Array(tracks.prefix(limit))
            populateAlbumArtworkThumbnailsForTracks(&tracks)
            // Fall back to track-embedded artwork for up to `limit` preview tiles.
            for index in tracks.indices where tracks[index].displayArtwork == nil {
                tracks[index].albumArtworkData = getArtworkData(
                    albumId: tracks[index].albumId,
                    trackId: tracks[index].trackId
                )
            }
            return tracks
        } catch {
            Logger.error("Failed to load preview tracks for playlist \(playlist.id): \(error)")
            return []
        }
    }

    private func fetchRegularPlaylistPreviewTracks(_ playlistId: UUID, limit: Int) throws -> [Track] {
        try dbQueue.read { db in
            let playlistTracks = try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == playlistId.uuidString)
                .order(PlaylistTrack.Columns.position)
                .limit(limit)
                .fetchAll(db)

            let trackIds = playlistTracks.map(\.trackId)
            guard !trackIds.isEmpty else { return [] }

            let tracks = try Track.filter(trackIds.contains(Track.Columns.trackId)).fetchAll(db)
            let trackDict = Dictionary(
                tracks.compactMap { track in track.trackId.map { ($0, track) } }
            ) { first, _ in first }

            return playlistTracks.compactMap { trackDict[$0.trackId] }
        }
    }
}
