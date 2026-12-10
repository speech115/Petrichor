//
// DatabaseManager class extension
//
// This extension contains the methods that read artwork for tracks, albums and artists:
// filling list rows with their album art and fetching display-size images and thumbnails.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Populate track album art from albums table, falling back to track's own artwork
    func populateAlbumArtworkForTracks(_ tracks: inout [Track], db: Database) throws {
        // Populate from albums table
        try populateAlbumArtwork(for: &tracks, db: db)
        
        // Fallback to track's own artwork when there's no album info associated with it
        try populateTrackArtwork(for: &tracks, db: db)
    }

    func populateAlbumArtworkForTracks(_ tracks: inout [Track]) {
        do {
            try dbQueue.read { db in
                try populateAlbumArtworkForTracks(&tracks, db: db)
            }
        } catch {
            Logger.error("Failed to populate album artwork: \(error)")
        }
    }

    /// Populate album artwork thumbnails for list rows.
    ///
    /// Artwork preload policy:
    /// - scroll lists (Songs / search / artist / album): do not call this;
    ///   visible `ArtworkTile` loaders fetch one row at a time;
    /// - mosaic headers (Discover / playlists): pass `limit` as the number of
    ///   covers needed — albums are scanned in track order until that many
    ///   thumbnails are assigned (not a hard `prefix(limit)` of tracks);
    func populateAlbumArtworkThumbnailsForTracks(_ tracks: inout [Track], limit: Int? = nil) {
        guard !tracks.isEmpty else { return }

        let (albumIds, fallbackTrackIds) = collectThumbnailCandidateIDs(from: tracks, limit: limit)

        do {
            try dbQueue.read { db in
                let thumbnailMap = try fetchAlbumThumbnails(for: albumIds, in: db)
                let missingIds = trackIDsNeedingArtworkFallback(
                    in: tracks,
                    candidates: fallbackTrackIds,
                    albumThumbnails: thumbnailMap
                )
                let trackArtworkMap = try fetchTrackArtworkData(for: missingIds, in: db)
                assignThumbnails(
                    to: &tracks,
                    albumThumbnails: thumbnailMap,
                    trackArtwork: trackArtworkMap,
                    limit: limit
                )
            }
        } catch {
            Logger.error("Failed to populate album artwork thumbnails: \(error)")
        }
    }

    private func collectThumbnailCandidateIDs(
        from tracks: [Track],
        limit: Int?
    ) -> (albumIds: [Int64], trackIds: [Int64]) {
        guard let limit else {
            return (
                tracks.compactMap(\.albumId).removingDuplicates(),
                tracks.compactMap(\.trackId).removingDuplicates()
            )
        }
        var seenAlbums = Set<Int64>()
        var candidateAlbums: [Int64] = []
        var candidateTracks: [Int64] = []
        let headroom = max(limit * 4, limit)
        for track in tracks {
            if let albumId = track.albumId, candidateAlbums.count < headroom, seenAlbums.insert(albumId).inserted {
                candidateAlbums.append(albumId)
            }
            if candidateTracks.count < headroom, let trackId = track.trackId {
                candidateTracks.append(trackId)
            }
            if candidateAlbums.count >= headroom && candidateTracks.count >= headroom { break }
        }
        return (candidateAlbums, candidateTracks)
    }

    private func fetchAlbumThumbnails(for albumIds: [Int64], in db: Database) throws -> [Int64: Data] {
        guard !albumIds.isEmpty else { return [:] }
        let request = Album
            .select(Album.Columns.id, Album.Columns.artworkThumbnail)
            .filter(albumIds.contains(Album.Columns.id))
        var map: [Int64: Data] = [:]
        for row in try Row.fetchAll(db, request) {
            if let id: Int64 = row["id"], let thumbnail: Data = row["artwork_thumbnail"] {
                map[id] = thumbnail
            }
        }
        return map
    }

    private func trackIDsNeedingArtworkFallback(
        in tracks: [Track],
        candidates: [Int64],
        albumThumbnails: [Int64: Data]
    ) -> [Int64] {
        let candidateSet = Set(candidates)
        var seen = Set<Int64>()
        var missing: [Int64] = []
        for track in tracks {
            guard let trackId = track.trackId, candidateSet.contains(trackId) else { continue }
            if let albumId = track.albumId, albumThumbnails[albumId] != nil { continue }
            if seen.insert(trackId).inserted {
                missing.append(trackId)
            }
        }
        return missing
    }

    private func fetchTrackArtworkData(for trackIds: [Int64], in db: Database) throws -> [Int64: Data] {
        guard !trackIds.isEmpty else { return [:] }
        let request = FullTrack
            .select(FullTrack.Columns.trackId, FullTrack.Columns.trackArtworkData)
            .filter(trackIds.contains(FullTrack.Columns.trackId))
            .filter(FullTrack.Columns.trackArtworkData != nil)
        var map: [Int64: Data] = [:]
        for row in try Row.fetchAll(db, request) {
            if let id: Int64 = row["id"], let artwork: Data = row["track_artwork_data"] {
                map[id] = artwork
            }
        }
        return map
    }

    private func assignThumbnails(
        to tracks: inout [Track],
        albumThumbnails: [Int64: Data],
        trackArtwork: [Int64: Data],
        limit: Int?
    ) {
        var filled = 0
        for i in tracks.indices {
            if let limit, filled >= limit { break }
            if let albumId = tracks[i].albumId, let thumbnail = albumThumbnails[albumId] {
                tracks[i].albumArtworkThumbnail = thumbnail
                filled += 1
            } else if let trackId = tracks[i].trackId, let artwork = trackArtwork[trackId] {
                tracks[i].albumArtworkThumbnail = artwork
                filled += 1
            }
        }
    }
    
    /// Address-fetch of one artwork — album art by album ID, falling back to
    /// the track's own artwork. Lazy lists (thousands of rows) must not pull
    /// every cover at once, so rows fetch individually as they appear.
    func getArtworkData(albumId: Int64?, trackId: Int64?) -> Data? {
        do {
            return try dbQueue.read { db in
                if let albumId,
                   let artwork: Data = try Album
                       .select(Album.Columns.artworkData)
                       .filter(Album.Columns.id == albumId)
                       .fetchOne(db)?[Album.Columns.artworkData] {
                    return artwork
                }

                guard let trackId else { return nil }
                return try FullTrack
                    .select(FullTrack.Columns.trackArtworkData)
                    .filter(FullTrack.Columns.trackId == trackId)
                    .fetchOne(db)?[FullTrack.Columns.trackArtworkData] as Data?
            }
        } catch {
            Logger.error("Failed to fetch artwork for track: \(error)")
            return nil
        }
    }

    /// One album image for a visible card. Lists read the thumbnail column
    /// only. Callers that still need a cover while thumbnails are migrating
    /// fall back through `getArtworkData(albumId:trackId:)` in
    /// `ArtworkDataLoader.trackListArtwork`, not here.
    func getAlbumArtworkThumbnail(albumId: Int64) -> Data? {
        do {
            return try dbQueue.read { db in
                try Row.fetchOne(
                    db,
                    sql: "SELECT artwork_thumbnail FROM albums WHERE id = ?",
                    arguments: [albumId]
                )?["artwork_thumbnail"] as Data?
            }
        } catch {
            Logger.error("Failed to fetch album thumbnail: \(error)")
            return nil
        }
    }

    /// One artist image for a visible row. Preserve the artist-image setting:
    /// while remote artist images are enabled, a row with no fetched source
    /// keeps its placeholder instead of silently falling back to album art.
    func getArtistArtworkThumbnail(name: String) -> Data? {
        getArtistArtworkThumbnails(names: [name])[name]
    }

    /// Batched artist thumbnail fetch for a set of artist names in one read.
    func getArtistArtworkThumbnails(names: [String]) -> [String: Data] {
        guard !names.isEmpty else { return [:] }
        let requiresFetchedImage = ArtistBioManager.shared.isArtistInfoFetchEnabled
        do {
            return try dbQueue.read { db in
                let placeholders = Array(repeating: "?", count: names.count).joined(separator: ", ")
                let sql = """
                    SELECT name, artwork_thumbnail, artwork_data, image_source
                    FROM artists
                    WHERE name IN (\(placeholders))
                    """
                var result: [String: Data] = [:]
                let rows = try Row.fetchCursor(db, sql: sql, arguments: StatementArguments(names))
                while let row = try rows.next() {
                    let name: String = row["name"]
                    let imageSource: String? = row["image_source"]
                    if requiresFetchedImage, imageSource == nil { continue }
                    if let data = (row["artwork_thumbnail"] as Data?) ?? (row["artwork_data"] as Data?) {
                        result[name] = data
                    }
                }
                return result
            }
        } catch {
            Logger.error("Failed to fetch artist thumbnails: \(error)")
            return [:]
        }
    }

    /// Populate album artwork for a single FullTrack
    func populateAlbumArtworkForFullTrack(_ track: inout FullTrack) {
        guard let albumId = track.albumId else { return }
        
        do {
            if let artworkData = try dbQueue.read({ db in
                try Album
                    .select(Album.Columns.artworkData)
                    .filter(Album.Columns.id == albumId)
                    .fetchOne(db)?[Album.Columns.artworkData] as Data?
            }) {
                track.albumArtworkData = artworkData
            }
        } catch {
            Logger.error("Failed to populate album artwork for full track: \(error)")
        }
    }

    // MARK: - Private Helpers

    private func populateAlbumArtwork(for tracks: inout [Track], db: Database) throws {
        let albumIds = tracks.compactMap(\.albumId).removingDuplicates()
        guard !albumIds.isEmpty else { return }
        let request = Album
            .select(Album.Columns.id, Album.Columns.artworkData)
            .filter(albumIds.contains(Album.Columns.id))
        let artworkMap: [Int64: Data] = try Row.fetchAll(db, request).reduce(into: [:]) { dict, row in
            if let id: Int64 = row["id"], let artwork: Data = row["artwork_data"] { dict[id] = artwork }
        }
        for i in tracks.indices {
            if let albumId = tracks[i].albumId, let artwork = artworkMap[albumId] {
                tracks[i].albumArtworkData = artwork
            }
        }
    }

    private func populateTrackArtwork(for tracks: inout [Track], db: Database) throws {
        let trackIds = tracks.filter { $0.albumArtworkData == nil }.compactMap(\.trackId)
        guard !trackIds.isEmpty else { return }
        let request = FullTrack
            .select(FullTrack.Columns.trackId, FullTrack.Columns.trackArtworkData)
            .filter(trackIds.contains(FullTrack.Columns.trackId))
            .filter(FullTrack.Columns.trackArtworkData != nil)
        let artworkMap: [Int64: Data] = try Row.fetchAll(db, request).reduce(into: [:]) { dict, row in
            if let id: Int64 = row["id"], let artwork: Data = row["track_artwork_data"] { dict[id] = artwork }
        }
        for i in tracks.indices where tracks[i].albumArtworkData == nil {
            if let trackId = tracks[i].trackId, let artwork = artworkMap[trackId] {
                tracks[i].albumArtworkData = artwork
            }
        }
    }
}
