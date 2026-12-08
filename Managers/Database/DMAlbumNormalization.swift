//
//  DMAlbumNormalization.swift
//  Petrichor
//
//  Album lookup/creation, artist linking, artwork/metadata updates, and compilation grouping.
//

import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Album Management

    /// Find or create an album with better duplicate prevention
    func findOrCreateAlbum(_ title: String, albumArtist: String?, in db: Database, cache: ScanLookupCache? = nil) throws -> Album {
        let normalizedTitle = Album.normalizeTitle(title)
        let normalizedArtistName = normalizedAlbumArtistName(albumArtist)
        let cacheKey = ScanLookupCache.albumKey(normalizedTitle, normalizedArtistName)

        if let cached = cache?.albums[cacheKey] {
            return cached
        }

        // Resolve a merged-away album to its canonical album via alias (see DMMerge).
        if let alias = try AlbumAlias.filter(AlbumAlias.Columns.normalizedKey == cacheKey).fetchOne(db),
           let canonical = try Album.fetchOne(db, key: alias.canonicalAlbumId) {
            cache?.albums[cacheKey] = canonical
            return canonical
        }

        if let existing = try findExistingAlbum(
            normalizedTitle: normalizedTitle,
            albumArtist: albumArtist,
            normalizedArtistName: normalizedArtistName,
            in: db
        ) {
            cache?.albums[cacheKey] = existing
            return existing
        }

        let album = Album(title: title)
        try album.insert(db)
        try attachPrimaryAlbumArtist(albumArtist, to: album, in: db, cache: cache)
        cache?.albums[cacheKey] = album
        return album
    }

    private func normalizedAlbumArtistName(_ albumArtist: String?) -> String? {
        guard let albumArtist, !albumArtist.isEmpty, albumArtist != "Unknown Artist" else {
            return nil
        }
        return ArtistParser.normalizeArtistName(albumArtist)
    }

    private func findExistingAlbum(
        normalizedTitle: String,
        albumArtist: String?,
        normalizedArtistName: String?,
        in db: Database
    ) throws -> Album? {
        if let albumArtist, let normalizedArtistName {
            guard let artist = try Artist
                .filter((Artist.Columns.name == albumArtist) || (Artist.Columns.normalizedName == normalizedArtistName))
                .fetchOne(db),
                  let artistId = artist.id else {
                return nil
            }
            // Album identity comes from the primary artist. A featured artist may own a
            // separate album with the same title.
            let albumIdsWithArtist = try AlbumArtist
                .filter(AlbumArtist.Columns.artistId == artistId)
                .filter(AlbumArtist.Columns.role == AlbumArtist.Role.primary)
                .filter(AlbumArtist.Columns.position == 0)
                .select(AlbumArtist.Columns.albumId, as: Int64.self)
                .fetchSet(db)
            return try Album
                .filter(Album.Columns.normalizedTitle == normalizedTitle)
                .filter(albumIdsWithArtist.contains(Album.Columns.id))
                .fetchOne(db)
        }

        // An unowned album may be reused, but an arbitrary artist-owned album must not be
        // claimed merely because its title matches.
        let albumIdsWithPrimaryArtist = try AlbumArtist
            .filter(AlbumArtist.Columns.role == AlbumArtist.Role.primary)
            .select(AlbumArtist.Columns.albumId, as: Int64.self)
            .fetchSet(db)
        return try Album
            .filter(Album.Columns.normalizedTitle == normalizedTitle)
            .filter(!albumIdsWithPrimaryArtist.contains(Album.Columns.id))
            .fetchOne(db)
    }

    private func attachPrimaryAlbumArtist(
        _ albumArtist: String?,
        to album: Album,
        in db: Database,
        cache: ScanLookupCache?
    ) throws {
        guard let albumArtist, !albumArtist.isEmpty, albumArtist != "Unknown Artist" else { return }
        let artist = try findOrCreateArtist(albumArtist, in: db, cache: cache)
        guard let artistId = artist.id, let albumId = album.id else { return }
        let relation = AlbumArtist(
            albumId: albumId,
            artistId: artistId,
            role: AlbumArtist.Role.primary,
            position: 0
        )
        try relation.insert(db)
    }

    /// Process album for a track
    func processTrackAlbum(_ track: inout FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard !track.album.isEmpty && track.album != "Unknown Album" else { return }

        let album = try findOrCreateAlbum(track.album, albumArtist: primaryAlbumArtistName(for: track), in: db, cache: cache)
        track.albumId = album.id

        if let albumId = album.id {
            try updateAlbumMetadata(albumId: albumId, from: track, in: db)
            if !track.artist.isEmpty && track.artist != "Unknown Artist" {
                try processAlbumArtists(albumId, artistString: track.artist, in: db, cache: cache)
            }
        }
    }

    /// The artist an album is grouped under: the album-artist tag, else "Various Artists" for a
    /// compilation (so it doesn't fragment into one album per track artist), else the first
    /// track artist.
    private func primaryAlbumArtistName(for track: FullTrack) -> String? {
        if let albumArtist = track.albumArtist, !albumArtist.isEmpty {
            return albumArtist
        }
        if track.compilation {
            return "Various Artists"
        }
        guard !track.artist.isEmpty && track.artist != "Unknown Artist" else { return nil }
        return ArtistParser.parse(track.artist, role: TrackArtist.Role.artist).first
    }

    /// Re-creates the album-artist rows of the album a track already belongs to, the way
    /// `findOrCreateAlbum` and `processTrackAlbum` create them for a new album. For a rebuild
    /// that cleared `album_artists`: matching the album again by title and artist would find
    /// nothing and create a second album row the track never points at.
    func relinkAlbumArtists(_ albumId: Int64, for track: FullTrack, in db: Database) throws {
        let hasPrimary = try AlbumArtist
            .filter(AlbumArtist.Columns.albumId == albumId)
            .filter(AlbumArtist.Columns.role == AlbumArtist.Role.primary)
            .fetchCount(db) > 0
        if !hasPrimary, let name = primaryAlbumArtistName(for: track), name != "Unknown Artist",
           let artistId = try findOrCreateArtist(name, in: db).id {
            try AlbumArtist(albumId: albumId, artistId: artistId, role: AlbumArtist.Role.primary, position: 0).insert(db)
        }
        if !track.artist.isEmpty && track.artist != "Unknown Artist" {
            try processAlbumArtists(albumId, artistString: track.artist, in: db)
        }
    }

    private func processAlbumArtists(_ albumId: Int64, artistString: String, in db: Database, cache: ScanLookupCache? = nil) throws {
        let artistNames = ArtistParser.parse(artistString, role: TrackArtist.Role.artist)
        let existingAlbumArtists = try AlbumArtist.filter(AlbumArtist.Columns.albumId == albumId).fetchAll(db)
        var linkedArtistIds = Set(existingAlbumArtists.map { $0.artistId })

        for (index, artistName) in artistNames.enumerated() {
            let artist = try findOrCreateArtist(artistName, in: db, cache: cache)
            guard let artistId = artist.id, linkedArtistIds.insert(artistId).inserted else { continue }

            let role = (existingAlbumArtists.isEmpty && index == 0)
                ? AlbumArtist.Role.primary
                : AlbumArtist.Role.featured
            let albumArtist = AlbumArtist(
                albumId: albumId,
                artistId: artistId,
                role: role,
                position: existingAlbumArtists.count + index
            )
            try albumArtist.insert(db)
        }
    }

    private func updateAlbumMetadata(albumId: Int64, from track: FullTrack, in db: Database) throws {
        guard let album = try Album.fetchOne(db, key: albumId) else { return }

        var needsUpdate = false
        let parsedYear = (!track.year.isEmpty && track.year != "Unknown Year")
            ? Int(track.year).flatMap { (1900...2100).contains($0) ? $0 : nil }
            : nil
        needsUpdate = fillIfNil(&album.releaseYear, with: parsedYear) || needsUpdate
        needsUpdate = fillIfNil(&album.releaseDate, with: track.releaseDate) || needsUpdate
        needsUpdate = raiseIfLarger(&album.totalTracks, candidate: track.totalTracks) || needsUpdate
        needsUpdate = raiseIfLarger(&album.totalDiscs, candidate: track.totalDiscs) || needsUpdate
        needsUpdate = fillIfNil(&album.label, with: track.extendedMetadata?.label) || needsUpdate

        if needsUpdate {
            try album.update(db)
        }
    }

    private func fillIfNil<T>(_ target: inout T?, with value: T?) -> Bool {
        guard target == nil, let value else { return false }
        target = value
        return true
    }

    private func raiseIfLarger(_ target: inout Int?, candidate: Int?) -> Bool {
        guard let candidate, let current = target, candidate > current else { return false }
        target = candidate
        return true
    }

    /// Update album artwork
    func updateAlbumArtwork(
        _ albumId: Int64,
        artworkData: Data?,
        replacingExisting: Bool = false,
        in db: Database
    ) throws {
        guard let artworkData, !artworkData.isEmpty else { return }

        // A new scan fills missing artwork or missing thumbnails; a changed file replaces artwork.
        guard let album = try Album.fetchOne(db, key: albumId),
              album.artworkData == nil
                || album.artworkThumbnail == nil
                || (replacingExisting && album.artworkData != artworkData) else { return }
        album.artworkData = artworkData
        album.artworkThumbnail = ImageUtils.makeThumbnail(from: artworkData, source: "album: \(album.title)")
        try album.update(db)
    }

    // MARK: - Compilation Albums

    /// Group tracks that share a parent directory and album title under a single album.
    func normalizeCompilationAlbums() async throws {
        try await dbQueue.write { db in
            let tracks = try Track
                .filter(Track.Columns.isDuplicate == false)
                .filter(Track.Columns.albumId != nil)
                .fetchAll(db)

            var buckets: [String: [Track]] = [:]
            for track in tracks {
                let title = Album.normalizeTitle(track.album)
                guard !title.isEmpty else { continue }
                let dir = track.url.deletingLastPathComponent().path
                buckets["\(dir)|\(title)", default: []].append(track)
            }

            var groupedAlbums = 0
            for bucket in buckets.values where try self.consolidateCompilationBucket(bucket, in: db) {
                groupedAlbums += 1
            }
            if groupedAlbums > 0 {
                Logger.info("Normalized \(groupedAlbums) compilation album(s)")
            }
        }
    }

    private func consolidateCompilationBucket(_ bucket: [Track], in db: Database) throws -> Bool {
        let albumIds = Set(bucket.compactMap { $0.albumId })
        guard albumIds.count > 1 else { return false }

        // Canonical album: the one with the most tracks (ties -> lowest id).
        let counts = bucket.reduce(into: [Int64: Int]()) { tally, track in
            if let id = track.albumId { tally[id, default: 0] += 1 }
        }
        guard let canonicalId = counts.max(by: {
            $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key
        })?.key else { return false }

        let strays = bucket.filter { $0.albumId != canonicalId }.compactMap { $0.trackId }
        try Track.filter(strays.contains(Track.Columns.trackId))
            .updateAll(db, Track.Columns.albumId.set(to: canonicalId))
        try assignAlbumArtists(albumId: canonicalId, tracks: bucket, in: db)
        return true
    }

    /// Rebuild album_artists for a grouped album, using "Various Artists" as primary when tracks span multiple artists.
    private func assignAlbumArtists(albumId: Int64, tracks: [Track], in db: Database) throws {
        var names: [String] = []
        var seen = Set<String>()
        for track in tracks where !track.artist.isEmpty && track.artist != "Unknown Artist" {
            guard let primary = ArtistParser.parse(track.artist, role: TrackArtist.Role.artist).first else { continue }
            if seen.insert(ArtistParser.normalizeArtistName(primary)).inserted { names.append(primary) }
        }

        try AlbumArtist.filter(AlbumArtist.Columns.albumId == albumId).deleteAll(db)

        let ordered = names.count > 1 ? ["Various Artists"] + names : names
        for (index, name) in ordered.enumerated() {
            guard let artistId = try findOrCreateArtist(name, in: db).id else { continue }
            let role = index == 0 ? AlbumArtist.Role.primary : AlbumArtist.Role.featured
            try AlbumArtist(albumId: albumId, artistId: artistId, role: role, position: index).insert(db)
        }
    }
}
