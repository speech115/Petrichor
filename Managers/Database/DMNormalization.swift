//
// DatabaseManager class extension
//
// This extension contains artist, genre, and stats normalization helpers used during
// library ingestion and rebuilds.
//

import Foundation
import GRDB

/// Cache for entity lookups within a single write transaction to avoid redundant SELECTs
class ScanLookupCache {
    var artists: [String: Artist] = [:]        // normalizedName -> Artist
    var albums: [String: Album] = [:]          // compositeKey -> Album
    var genres: [String: Genre] = [:]          // name -> Genre

    static func albumKey(_ normalizedTitle: String, _ normalizedArtist: String?) -> String {
        "\(normalizedTitle)|\(normalizedArtist ?? "")"
    }
}

extension DatabaseManager {
    // MARK: - Artist Management

    /// Find or create an artist by name
    func findOrCreateArtist(_ name: String, in db: Database, cache: ScanLookupCache? = nil) throws -> Artist {
        let normalizedName = ArtistParser.normalizeArtistName(name)

        if let cached = cache?.artists[normalizedName] {
            return cached
        }

        if let existing = try Artist
            .filter(Artist.Columns.normalizedName == normalizedName)
            .fetchOne(db) {
            cache?.artists[normalizedName] = existing
            return existing
        }

        // Resolve a merged-away name to its canonical artist via alias (see DMMerge).
        if let alias = try ArtistAlias.filter(ArtistAlias.Columns.normalizedAlias == normalizedName).fetchOne(db),
           let canonical = try Artist.fetchOne(db, key: alias.canonicalArtistId) {
            cache?.artists[normalizedName] = canonical
            return canonical
        }

        let artist = Artist(name: name)
        try artist.insert(db)
        cache?.artists[normalizedName] = artist
        return artist
    }

    /// Process all artists for a track (artists, composers, album artists)
    func processTrackArtists(_ track: FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard let trackId = track.trackId else { return }

        if !track.artist.isEmpty && track.artist != "Unknown Artist" {
            try processArtistsForField(
                track.artist,
                trackId: trackId,
                role: TrackArtist.Role.artist,
                in: db,
                cache: cache
            )
        }

        if !track.composer.isEmpty && track.composer != "Unknown Composer" {
            try processArtistsForField(
                track.composer,
                trackId: trackId,
                role: TrackArtist.Role.composer,
                in: db,
                cache: cache
            )
        }

        // Process album artists; fall back to the track artist when there's no
        // album-artist tag so the track still groups under an album artist (matches
        // how most players treat a missing album-artist). See resolvedAlbumArtistField.
        if let albumArtistField = resolvedAlbumArtistField(for: track) {
            try processArtistsForField(
                albumArtistField,
                trackId: trackId,
                role: TrackArtist.Role.albumArtist,
                in: db,
                cache: cache
            )
        }
    }

    /// The album-artist field for a track: the album-artist tag when present, else the
    /// track artist as a fallback (nil when neither is meaningful). Shared by ingestion
    /// and the v12 backfill so both apply the same rule.
    func resolvedAlbumArtistField(for track: FullTrack) -> String? {
        if let albumArtist = track.albumArtist, !albumArtist.isEmpty {
            return albumArtist
        }
        guard !track.artist.isEmpty, track.artist != "Unknown Artist" else { return nil }
        return track.artist
    }

    func processArtistsForField(_ field: String, trackId: Int64, role: String, in db: Database, cache: ScanLookupCache? = nil) throws {
        // Pass the role so a name the user merged away resolves to its canonical artist here too.
        // `findOrCreateArtist` already does that for whole names, but only for names that survive
        // parsing intact - without the lookup, a merged name with a separator is split first.
        let artistNames = ArtistParser.parse(field, role: role)

        // Two names can resolve to one row (a merged-away name next to its canonical one);
        // a second link would violate the junction's primary key.
        var linkedArtistIds = Set<Int64>()
        for (index, artistName) in artistNames.enumerated() {
            let artist = try findOrCreateArtist(artistName, in: db, cache: cache)
            guard let artistId = artist.id, linkedArtistIds.insert(artistId).inserted else { continue }

            let trackArtist = TrackArtist(
                trackId: trackId,
                artistId: artistId,
                role: role,
                position: index
            )
            try trackArtist.insert(db)
        }
    }

    /// Update artist artwork
    func updateArtistArtwork(_ artistId: Int64, artworkData: Data?, in db: Database) throws {
        guard let artworkData, !artworkData.isEmpty else { return }

        guard let artist = try Artist.fetchOne(db, key: artistId),
              artist.artworkData == nil else { return }
        artist.artworkData = artworkData
        artist.artworkThumbnail = ImageUtils.makeThumbnail(from: artworkData, source: "artist: \(artist.name)")
        try artist.update(db)
    }

    // MARK: - Genre Management

    /// Find or create genres for a track
    func processTrackGenres(_ track: FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard let trackId = track.trackId,
              !track.genre.isEmpty && track.genre != "Unknown Genre" else { return }

        // Genres might be separated by various delimiters, and multi-value tags repeat one
        // ("Electronic; Electronic/Dance"): a second link would violate the primary key.
        let genreNames = track.genre
            .split(separator: ";")
            .flatMap { $0.split(separator: "/") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .removingDuplicates()

        for genreName in genreNames {
            let genre = try findOrCreateGenre(String(genreName), in: db, cache: cache)
            guard let genreId = genre.id else { continue }
            try TrackGenre(trackId: trackId, genreId: genreId).insert(db)
        }
    }

    private func findOrCreateGenre(_ name: String, in db: Database, cache: ScanLookupCache? = nil) throws -> Genre {
        if let cached = cache?.genres[name] {
            return cached
        }

        if let existing = try Genre
            .filter(Genre.Columns.name == name)
            .fetchOne(db) {
            cache?.genres[name] = existing
            return existing
        }

        var genre = Genre(name: name)
        try genre.insert(db)
        cache?.genres[name] = genre
        return genre
    }

    // MARK: - Stats Update

    /// Update artist and album statistics
    func updateEntityStats(in db: Database) throws {
        try updateArtistStats(in: db)
        try updateAlbumStats(in: db)
    }

    /// Recompute totalTracks and totalAlbums for every artist in a single SQL statement.
    /// Only rows whose counts change are written: artwork BLOBs live in the row,
    /// so a blanket UPDATE rewrote the whole table on every scan.
    func updateArtistStats(in db: Database) throws {
        // GRDB's query interface can't express correlated subqueries bound
        // to the UPDATE's outer row so we're using raw SQL here.
        try db.execute(sql: """
            UPDATE artists
            SET total_tracks = stats.tracks, total_albums = stats.albums, updated_at = ?
            FROM (
                SELECT a.id,
                    (
                        SELECT COUNT(DISTINCT ta.track_id)
                        FROM track_artists ta
                        JOIN tracks t ON t.id = ta.track_id
                        WHERE ta.artist_id = a.id
                          AND ta.role = 'artist'
                          AND t.is_duplicate = 0
                    ) AS tracks,
                    (
                        SELECT COUNT(DISTINCT album_id)
                        FROM album_artists
                        WHERE artist_id = a.id
                    ) AS albums
                FROM artists a
            ) AS stats
            WHERE stats.id = artists.id
              AND (artists.total_tracks IS NOT stats.tracks OR artists.total_albums IS NOT stats.albums)
            """, arguments: [Date()])
    }

    /// Recompute totalTracks for every album in a single SQL statement, writing
    /// only the rows whose count changes (see `updateArtistStats`).
    func updateAlbumStats(in db: Database) throws {
        // GRDB's query interface can't express correlated subqueries bound
        // to the UPDATE's outer row so we're using raw SQL here.
        try db.execute(sql: """
            UPDATE albums
            SET total_tracks = stats.tracks, updated_at = ?
            FROM (
                SELECT a.id,
                    (
                        SELECT COUNT(*)
                        FROM tracks
                        WHERE tracks.album_id = a.id
                          AND tracks.is_duplicate = 0
                    ) AS tracks
                FROM albums a
            ) AS stats
            WHERE stats.id = albums.id AND albums.total_tracks IS NOT stats.tracks
            """, arguments: [Date()])
    }
}
