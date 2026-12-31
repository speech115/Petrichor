//
// DatabaseManager extension: grouping compilation tracks under one album.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Group tracks of one release that share a parent directory and album title under a single album.
    func normalizeCompilationAlbums() async throws {
        try await dbQueue.write { db in
            let tracks = try Track
                .filter(Track.Columns.isDuplicate == false)
                .filter(Track.Columns.albumId != nil)
                .fetchAll(db)

            var folders: [String: [String: [Track]]] = [:]
            for track in tracks {
                let title = Album.normalizeTitle(track.album)
                guard !title.isEmpty else { continue }
                let dir = track.url.deletingLastPathComponent().path
                folders[dir, default: [:]][title, default: []].append(track)
            }

            var groupedAlbums = 0
            for titles in folders.values {
                // A folder with a single title is that album; a mixed folder may hold
                // unrelated releases that share a title.
                let buckets = titles.count == 1 ? Array(titles.values) : titles.values.flatMap(self.splitByRelease)
                for bucket in buckets where try self.consolidateCompilationBucket(bucket, in: db) {
                    groupedAlbums += 1
                }
            }
            if groupedAlbums > 0 {
                Logger.info("Normalized \(groupedAlbums) compilation album(s)")
            }
        }
    }

    /// Splits same-titled tracks into releases. Album artists that share a release year belong
    /// to one release. Tracks without an album artist or year cannot be told apart, so they
    /// join the release when there is only one and stay together otherwise.
    private func splitByRelease(_ tracks: [Track]) -> [[Track]] {
        var undated: [Track] = []
        var byArtist: [String: (years: Set<String>, tracks: [Track])] = [:]
        for track in tracks {
            let year = String(track.year.prefix(4))
            guard let artist = normalizedAlbumArtistName(track.albumArtist), Int(year) != nil else {
                undated.append(track)
                continue
            }
            byArtist[artist, default: ([], [])].years.insert(year)
            byArtist[artist, default: ([], [])].tracks.append(track)
        }

        var releases: [(years: Set<String>, tracks: [Track])] = []
        for artist in byArtist.values {
            let same = releases.filter { !$0.years.isDisjoint(with: artist.years) }
            releases.removeAll { !$0.years.isDisjoint(with: artist.years) }
            releases.append(same.reduce(artist) { ($0.years.union($1.years), $0.tracks + $1.tracks) })
        }
        guard releases.count > 1 else { return [tracks] }
        return releases.map(\.tracks) + [undated]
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
