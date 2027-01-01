//
// DatabaseManager class extension
//
// This extension contains single-track inspection, insertion, and update helpers.
//

import Foundation
import GRDB

extension DatabaseManager {
    func processFile(
        _ fileURL: URL,
        folderId: Int64,
        context: TrackBatchContext
    ) async -> (URL, TrackProcessResult) {
        let externalArtwork = await resolveExternalArtwork(for: fileURL, context: context)
        do {
            if let existingTrack = context.existingTracksByPath[LibraryPathStore.storedPath(for: fileURL)] {
                return try await processExistingFile(
                    existingTrack,
                    fileURL: fileURL,
                    folderId: folderId,
                    externalArtwork: externalArtwork,
                    context: context
                )
            }
            return await buildNewTrackResult(
                fileURL: fileURL,
                folderId: folderId,
                externalArtwork: externalArtwork,
                artworkCache: context.artworkCache
            )
        } catch {
            Logger.error("Error processing file \(fileURL.lastPathComponent): \(error)")
            return (fileURL, .skipped)
        }
    }

    private func resolveExternalArtwork(for fileURL: URL, context: TrackBatchContext) async -> Data? {
        let directory = fileURL.deletingLastPathComponent()
        if let eager = context.artworkMap[directory] {
            return eager
        }
        return await context.lazyArtwork?.getArtwork(for: directory)
    }

    private func buildNewTrackResult(
        fileURL: URL,
        folderId: Int64,
        externalArtwork: Data?,
        artworkCache: ArtworkCompressionCache
    ) async -> (URL, TrackProcessResult) {
        let metadata = await MetadataEngine.extractMetadata(
            from: fileURL,
            externalArtwork: externalArtwork,
            artworkCache: artworkCache
        )
        var fullTrack = FullTrack(url: fileURL)
        fullTrack.folderId = folderId
        applyMetadataToTrack(&fullTrack, from: metadata, at: fileURL)
        return (fileURL, .new(fullTrack, metadata))
    }

    private func processExistingFile(
        _ existingTrack: Track,
        fileURL: URL,
        folderId: Int64,
        externalArtwork: Data?,
        context: TrackBatchContext
    ) async throws -> (URL, TrackProcessResult) {
        guard let existingFullTrack = try await existingTrack.fullTrack(using: dbQueue) else {
            return await buildNewTrackResult(
                fileURL: fileURL,
                folderId: folderId,
                externalArtwork: externalArtwork,
                artworkCache: context.artworkCache
            )
        }

        if context.hardRefresh {
            return await extractUpdatedTrack(
                existingFullTrack,
                fileURL: fileURL,
                externalArtwork: externalArtwork,
                artworkCache: context.artworkCache
            )
        }
        if let modified = try await refreshModifiedTrackIfNeeded(existingFullTrack, fileURL: fileURL, externalArtwork: externalArtwork) {
            return modified
        }
        return await repairMissingAlbumArtworkIfNeeded(
            existingTrack: existingTrack,
            existingFullTrack: existingFullTrack,
            fileURL: fileURL,
            externalArtwork: externalArtwork,
            context: context
        )
    }

    private func extractUpdatedTrack(
        _ existingFullTrack: FullTrack,
        fileURL: URL,
        externalArtwork: Data?,
        artworkCache: ArtworkCompressionCache
    ) async -> (URL, TrackProcessResult) {
        let metadata = await MetadataEngine.extractMetadata(
            from: fileURL,
            externalArtwork: externalArtwork,
            artworkCache: artworkCache
        )
        var updatedTrack = existingFullTrack
        _ = updateTrackIfNeeded(&updatedTrack, with: metadata, at: fileURL)
        return (fileURL, .update(updatedTrack, metadata))
    }

    private func refreshModifiedTrackIfNeeded(
        _ existingFullTrack: FullTrack,
        fileURL: URL,
        externalArtwork: Data?
    ) async throws -> (URL, TrackProcessResult)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let modDate = attributes[.modificationDate] as? Date,
              let storedModDate = existingFullTrack.dateModified,
              abs(modDate.timeIntervalSince(storedModDate)) > 1.0 else {
            return nil
        }

        let metadata = await MetadataEngine.extractMetadata(from: fileURL, externalArtwork: externalArtwork)
        var updatedTrack = existingFullTrack
        let hasChanges = updateTrackIfNeeded(&updatedTrack, with: metadata, at: fileURL)
        return (fileURL, hasChanges ? .update(updatedTrack, metadata) : .skipped)
    }

    private func repairMissingAlbumArtworkIfNeeded(
        existingTrack: Track,
        existingFullTrack: FullTrack,
        fileURL: URL,
        externalArtwork: Data?,
        context: TrackBatchContext
    ) async -> (URL, TrackProcessResult) {
        // Repair albums left without artwork (e.g. created during a
        // background normalization pass) without rewriting files that
        // genuinely have no embedded cover.
        guard let albumId = existingTrack.albumId, context.albumIdsMissingArtwork.contains(albumId) else {
            return (fileURL, .skipped)
        }
        let metadata = await MetadataEngine.extractMetadata(
            from: fileURL,
            externalArtwork: externalArtwork,
            artworkCache: context.artworkCache
        )
        guard let artworkData = metadata.artworkData, !artworkData.isEmpty else {
            return (fileURL, .skipped)
        }
        var updatedTrack = existingFullTrack
        _ = updateTrackIfNeeded(&updatedTrack, with: metadata, at: fileURL)
        return (fileURL, .update(updatedTrack, metadata))
    }

    func processNewTrack(_ track: FullTrack, metadata: TrackMetadata, in db: Database, cache: ScanLookupCache? = nil) throws {
        var mutableTrack = track
        try processTrackAlbum(&mutableTrack, in: db, cache: cache)
        try mutableTrack.insert(db)

        if mutableTrack.trackId == nil {
            mutableTrack.trackId = db.lastInsertedRowID
        }
        guard let trackId = mutableTrack.trackId else {
            throw DatabaseError.invalidTrackId
        }

        Logger.info("Added new track: \(mutableTrack.title) (ID: \(trackId))")
        try processTrackArtists(mutableTrack, in: db, cache: cache)
        try processTrackGenres(mutableTrack, in: db, cache: cache)
        try applyTrackArtworkToEntities(
            trackId: trackId,
            albumId: mutableTrack.albumId,
            artworkData: metadata.artworkData,
            replacingAlbumArtwork: false,
            in: db
        )
        #if DEBUG
        logTrackMetadata(mutableTrack)
        #endif
    }

    func processUpdatedTrack(_ track: FullTrack, metadata: TrackMetadata, in db: Database, cache: ScanLookupCache? = nil) throws {
        var mutableTrack = track
        try processTrackAlbum(&mutableTrack, in: db, cache: cache)
        preserveUserTrackStats(&mutableTrack, in: db)
        try mutableTrack.update(db)

        guard let trackId = mutableTrack.trackId else {
            throw DatabaseError.invalidTrackId
        }

        Logger.info("Updated track: \(mutableTrack.title) (ID: \(trackId))")
        try TrackArtist.filter(TrackArtist.Columns.trackId == trackId).deleteAll(db)
        try TrackGenre.filter(TrackGenre.Columns.trackId == trackId).deleteAll(db)
        try processTrackArtists(mutableTrack, in: db, cache: cache)
        try processTrackGenres(mutableTrack, in: db, cache: cache)
        try applyTrackArtworkToEntities(
            trackId: trackId,
            albumId: mutableTrack.albumId,
            artworkData: metadata.artworkData,
            replacingAlbumArtwork: true,
            in: db
        )
    }

    private func preserveUserTrackStats(_ track: inout FullTrack, in db: Database) {
        // The scan read this row before this write. Favorites and play counts
        // set since (a tap, or the other device's journal) must survive it.
        guard let trackId = track.trackId,
              let current = try? Row.fetchOne(
                  db,
                  sql: "SELECT is_favorite, date_favorited, play_count, last_played_date FROM tracks WHERE id = ?",
                  arguments: [trackId]
              ) else {
            return
        }
        track.isFavorite = current["is_favorite"]
        track.dateFavorited = current["date_favorited"]
        track.playCount = current["play_count"]
        track.lastPlayedDate = current["last_played_date"]
    }

    private func applyTrackArtworkToEntities(
        trackId: Int64,
        albumId: Int64?,
        artworkData: Data?,
        replacingAlbumArtwork: Bool,
        in db: Database
    ) throws {
        guard let artworkData, !artworkData.isEmpty else { return }
        let artistIds = try TrackArtist
            .filter(TrackArtist.Columns.trackId == trackId)
            .select(TrackArtist.Columns.artistId, as: Int64.self)
            .distinct()
            .fetchAll(db)
        for artistId in artistIds {
            try updateArtistArtwork(artistId, artworkData: artworkData, in: db)
        }
        if let albumId {
            try updateAlbumArtwork(albumId, artworkData: artworkData, replacingExisting: replacingAlbumArtwork, in: db)
        }
    }

    // MARK: - Metadata Logging

    private func logTrackMetadata(_ track: FullTrack) {
        if let extendedMetadata = track.extendedMetadata {
            let fields = [
                extendedMetadata.isrc.map { "ISRC: \($0)" },
                extendedMetadata.label.map { "Label: \($0)" },
                extendedMetadata.conductor.map { "Conductor: \($0)" },
                extendedMetadata.producer.map { "Producer: \($0)" }
            ].compactMap(\.self)
            if !fields.isEmpty {
                Logger.info("Extended metadata: \(fields.joined(separator: ", "))")
            }
        }
        if track.artist.contains(";") || track.artist.contains(",") || track.artist.contains("&") {
            Logger.info("Multi-artist track: \(track.artist)")
        }
        if let albumArtist = track.albumArtist, albumArtist != track.artist {
            Logger.info("Album artist differs: \(albumArtist)")
        }
    }
}
