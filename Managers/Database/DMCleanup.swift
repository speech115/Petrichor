//
// DatabaseManager class extension
//
// Cleans up orphaned database entries on folder updates when tracks are
// removed or updated.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Clean up all orphaned data in the database.
    func cleanupOrphanedData() async throws {
        Logger.info("Starting comprehensive database cleanup...")

        try await dbQueue.write { db in
            var deletedCounts: [String: Int] = [:]
            try self.cleanupOrphanedJunctionRows(in: db, counts: &deletedCounts)
            try self.cleanupOrphanedEntities(in: db, counts: &deletedCounts)
            try self.cleanupOrphanedExtendedMetadata(in: db, counts: &deletedCounts)
            self.logCleanupSummary(deletedCounts)
        }
    }

    private func cleanupOrphanedJunctionRows(in db: Database, counts: inout [String: Int]) throws {
        let queries: [(key: String, sql: String)] = [
            ("track_artists", "DELETE FROM track_artists WHERE track_id NOT IN (SELECT id FROM tracks)"),
            ("track_genres", "DELETE FROM track_genres WHERE track_id NOT IN (SELECT id FROM tracks)"),
            ("album_artists", "DELETE FROM album_artists WHERE album_id NOT IN (SELECT id FROM albums)"),
            ("playlist_tracks", "DELETE FROM playlist_tracks WHERE track_id NOT IN (SELECT id FROM tracks)")
        ]
        for query in queries {
            try db.execute(sql: query.sql)
            counts[query.key] = Int(db.changesCount)
        }
    }

    private func cleanupOrphanedEntities(in db: Database, counts: inout [String: Int]) throws {
        // Album-only artists (e.g. canonical "Various Artists") have no track_artists
        // rows, so union both junction tables before pruning artists.
        let artistsWithTracks = try TrackArtist.select(TrackArtist.Columns.artistId, as: Int64.self).distinct().fetchSet(db)
        let artistsWithAlbums = try AlbumArtist.select(AlbumArtist.Columns.artistId, as: Int64.self).distinct().fetchSet(db)
        let referencedArtists = artistsWithTracks.union(artistsWithAlbums)
        let artistsToDelete = try Artist.select(Artist.Columns.id, as: Int64.self).fetchSet(db).subtracting(referencedArtists)
        if !artistsToDelete.isEmpty {
            counts["artists"] = try Artist.filter(artistsToDelete.contains(Artist.Columns.id)).deleteAll(db)
        }

        let albumsWithTracks = try Track
            .select(Track.Columns.albumId, as: Int64?.self)
            .filter(Track.Columns.albumId != nil)
            .distinct()
            .fetchSet(db)
            .compactMap(\.self)
        let albumsToDelete = try Album.select(Album.Columns.id, as: Int64.self).fetchSet(db).subtracting(albumsWithTracks)
        if !albumsToDelete.isEmpty {
            counts["albums"] = try Album.filter(albumsToDelete.contains(Album.Columns.id)).deleteAll(db)
        }

        let genresWithTracks = try TrackGenre.select(TrackGenre.Columns.genreId, as: Int64.self).distinct().fetchSet(db)
        let genresToDelete = try Genre.select(Genre.Columns.id, as: Int64.self).fetchSet(db).subtracting(genresWithTracks)
        if !genresToDelete.isEmpty {
            counts["genres"] = try Genre.filter(genresToDelete.contains(Genre.Columns.id)).deleteAll(db)
        }
    }

    private func cleanupOrphanedExtendedMetadata(in db: Database, counts: inout [String: Int]) throws {
        guard try db.tableExists("extended_metadata") else { return }
        try db.execute(sql: "DELETE FROM extended_metadata WHERE track_id NOT IN (SELECT id FROM tracks)")
        counts["extended_metadata"] = Int(db.changesCount)
    }

    private func logCleanupSummary(_ deletedCounts: [String: Int]) {
        var totalDeleted = 0
        for (table, count) in deletedCounts where count > 0 {
            Logger.info("Cleaned up \(count) orphaned entries from \(table)")
            totalDeleted += count
        }

        if totalDeleted > 0 {
            Logger.info("Database cleanup completed: \(totalDeleted) total orphaned entries removed")
        } else {
            Logger.info("Database cleanup completed: No orphaned entries found")
        }
    }
}
