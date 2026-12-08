//
// Artist-related background migrations (v9 rebuild artist associations,
// v12 backfill album-artist associations).
//

import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - v9: Load Known Artists & Rebuild Artist Associations

    private struct ArtistMigrationOffsetProgress: Codable {
        let offset: Int
    }

    func loadKnownArtistsAndRebuild(progress: String?) async {
        await NotificationManager.shared.startActivity(String(localized: "Updating Artists..."))
        let resumeOffset = decodeMigrationProgress(progress, as: ArtistMigrationOffsetProgress.self)?.offset ?? 0
        if resumeOffset > 0 {
            Logger.info("Resuming known artists migration at offset \(resumeOffset)")
        }

        do {
            try await rebuildArtistAssociations(resumeOffset: resumeOffset)
            completeBackgroundMigration(Self.knownArtistsMigrationIdentifier)
            await NotificationManager.shared.stopActivity()
            await NotificationManager.shared.addMessage(.info, String(localized: "Artists information updated successfully"))
            Logger.info("Known artists migration completed")
        } catch {
            await NotificationManager.shared.stopActivity()
            await NotificationManager.shared.addMessage(.error, String(localized: "Failed to update artists information"))
            Logger.error("Known artists migration failed: \(error)")
        }
    }

    /// Rebuild all TrackArtist/AlbumArtist associations using updated parser. Duplicates are
    /// rebuilt too: ingestion links them like any track, and the stats leave them out.
    private func rebuildArtistAssociations(resumeOffset: Int) async throws {
        let totalTracks = try await dbQueue.read { db in try FullTrack.fetchCount(db) }
        guard totalTracks > 0 else {
            Logger.info("No tracks to rebuild artist associations for")
            return
        }

        Logger.info("Rebuilding artist associations for \(totalTracks) tracks")
        try await runArtistRebuildBatches(resumeOffset: resumeOffset, totalTracks: totalTracks)
        try await cleanupOrphanedData()
    }

    private func runArtistRebuildBatches(resumeOffset: Int, totalTracks: Int) async throws {
        try await Task.detached(priority: .utility) { [dbQueue, weak self] in
            guard let self else { return }

            ArtistParser.loadKnownArtists()
            // Balanced unload even if a batch write below throws, so the retain count can't leak.
            defer { ArtistParser.unloadKnownArtists() }

            if resumeOffset == 0 {
                try await self.clearArtistAndAlbumAssociations()
            }

            let batchSize = 500
            var offset = resumeOffset
            while offset < totalTracks {
                let tracks = try await dbQueue.read { [offset] db in
                    try FullTrack.order(FullTrack.Columns.trackId).limit(batchSize, offset: offset).fetchAll(db)
                }
                if tracks.isEmpty { break }

                offset += tracks.count
                // The offset commits with its batch, so a resume never rebuilds a batch twice.
                try await dbQueue.write { [offset] db in
                    try self.rebuildArtistBatch(tracks, in: db)
                    try self.saveKnownArtistsProgress(offset: offset, in: db)
                }
                await NotificationManager.shared.updateActivityProgress(current: offset, total: totalTracks)
            }

            try await dbQueue.write { db in try self.updateEntityStats(in: db) }
            Logger.info("Artist associations rebuild completed")
        }.value
    }

    private func clearArtistAndAlbumAssociations() async throws {
        _ = try await dbQueue.write { db in
            try TrackArtist.deleteAll(db)
            try AlbumArtist.deleteAll(db)
            try Artist.updateAll(db, Artist.Columns.totalTracks.set(to: 0), Artist.Columns.totalAlbums.set(to: 0))
            try Album.updateAll(db, Album.Columns.totalTracks.set(to: 0))
        }
        Logger.info("Cleared existing artist/album associations")
    }

    private func rebuildArtistBatch(_ tracks: [FullTrack], in db: Database) throws {
        for var track in tracks {
            try processTrackArtists(track, in: db)
            // A track keeps its album row (artwork, merges); only cleared album_artists rows return.
            if let albumId = track.albumId, try Album.exists(db, key: albumId) {
                try relinkAlbumArtists(albumId, for: track, in: db)
            } else if let trackId = track.trackId {
                try processTrackAlbum(&track, in: db)
                try FullTrack.filter(FullTrack.Columns.trackId == trackId)
                    .updateAll(db, FullTrack.Columns.albumId.set(to: track.albumId))
                if let albumId = track.albumId,
                   let artworkData = track.trackArtworkData,
                   !artworkData.isEmpty {
                    try updateAlbumArtwork(albumId, artworkData: artworkData, in: db)
                }
            }
        }
    }

    private func saveKnownArtistsProgress(offset: Int, in db: Database) throws {
        let data = try JSONEncoder().encode(ArtistMigrationOffsetProgress(offset: offset))
        try db.execute(
            sql: "UPDATE background_migrations SET progress = ? WHERE identifier = ?",
            arguments: [String(bytes: data, encoding: .utf8), Self.knownArtistsMigrationIdentifier]
        )
    }

    // MARK: - v12: Backfill album-artist associations

    func backfillAlbumArtists(progress: String?) async {
        await NotificationManager.shared.startActivity(String(localized: "Updating album artists..."))
        let resumeOffset = decodeMigrationProgress(progress, as: ArtistMigrationOffsetProgress.self)?.offset ?? 0
        if resumeOffset > 0 {
            Logger.info("Resuming album-artist backfill at offset \(resumeOffset)")
        }

        do {
            try await performAlbumArtistBackfill(resumeOffset: resumeOffset)
            completeBackgroundMigration(Self.albumArtistBackfillIdentifier)
            await NotificationManager.shared.stopActivity()
            Logger.info("Album-artist backfill completed")
        } catch {
            // Leave the migration unfinished (completed_at stays NULL) so it resumes
            // from the saved offset on next launch. Never rethrow - don't crash launch.
            await NotificationManager.shared.stopActivity()
            Logger.error("Album-artist backfill failed (will resume next launch): \(error)")
        }
    }

    /// Backfills a `role='album_artist'` junction row (falling back to the track
    /// artist) for tracks that have none. Resumable (saved offset) and idempotent
    /// (per-track existence check); append-only, never clearing existing rows.
    private func performAlbumArtistBackfill(resumeOffset: Int) async throws {
        let totalTracks = try await dbQueue.read { db in try Track.fetchCount(db) }
        guard totalTracks > 0 else { return }

        Logger.info("Backfilling album artists across \(totalTracks) tracks")
        try await Task.detached(priority: .utility) { [dbQueue, weak self] in
            guard let self else { return }

            let batchSize = 500
            var offset = resumeOffset
            while offset < totalTracks {
                let tracks = try await dbQueue.read { [offset] db in
                    try FullTrack.order(FullTrack.Columns.trackId).limit(batchSize, offset: offset).fetchAll(db)
                }
                if tracks.isEmpty { break }

                try await dbQueue.write { db in try self.backfillAlbumArtistBatch(tracks, in: db) }
                offset += tracks.count
                await NotificationManager.shared.updateActivityProgress(current: offset, total: totalTracks)
                self.saveMigrationProgress(
                    ArtistMigrationOffsetProgress(offset: offset),
                    identifier: Self.albumArtistBackfillIdentifier
                )
            }
        }.value
    }

    private func backfillAlbumArtistBatch(_ tracks: [FullTrack], in db: Database) throws {
        for track in tracks {
            guard let trackId = track.trackId else { continue }
            let alreadyLinked = try TrackArtist
                .filter(TrackArtist.Columns.trackId == trackId)
                .filter(TrackArtist.Columns.role == TrackArtist.Role.albumArtist)
                .fetchCount(db) > 0
            if alreadyLinked { continue }
            guard let field = resolvedAlbumArtistField(for: track) else { continue }
            try processArtistsForField(field, trackId: trackId, role: TrackArtist.Role.albumArtist, in: db)
        }
    }
}
