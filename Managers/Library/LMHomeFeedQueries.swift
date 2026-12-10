import Foundation

struct HomeFeedQueryResult {
    let heavyRotation: [AlbumEntity]
    let recentlyAdded: [AlbumEntity]
    let rediscover: [AlbumEntity]
    let artists: [ArtistEntity]
}

extension LibraryManager {
    /// Computes offline Home shelves (Heavy Rotation, Recently Added, Rediscover,
    /// and Favorite Artists) in one narrow database pass plus batched metadata/artwork reads.
    nonisolated func homeFeedAlbumsAndArtists(
        excludingFromHeavy: Set<Int64>,
        trackCountsByAlbumID: [Int64: Int],
        now: Date = Date()
    ) -> HomeFeedQueryResult {
        let (rows, canonicalArtistsByTrack) = databaseManager.getHomeFeedInputs()
        guard !rows.isEmpty else {
            return HomeFeedQueryResult(heavyRotation: [], recentlyAdded: [], rediscover: [], artists: [])
        }

        let signals = makeHomeTrackSignals(from: rows)
        let artistSignals = makeArtistSignals(from: rows, canonicalByTrack: canonicalArtistsByTrack)

        let heavyIDs = HomeFeedBuilder.heavyRotationAlbumIDs(from: signals, excluding: excludingFromHeavy, limit: 10)
        let addedIDs = HomeFeedBuilder.recentlyAddedAlbumIDs(from: signals, limit: 10)
        let rediscoverIDs = HomeFeedBuilder.rediscoverAlbumIDs(
            from: signals, now: now, staleDays: 14, excluding: excludingFromHeavy, limit: 8
        )
        let topArtists = HomeFeedBuilder.topArtistNames(
            from: artistSignals,
            unknownPlaceholder: LibraryFilterType.artists.unknownPlaceholder,
            limit: 10
        )

        let neededAlbumIDs = Array(Set(heavyIDs + addedIDs + rediscoverIDs))
        let albumLookup = buildHomeAlbumLookup(
            from: rows,
            neededAlbumIDs: neededAlbumIDs,
            trackCountsByAlbumID: trackCountsByAlbumID
        )

        return HomeFeedQueryResult(
            heavyRotation: heavyIDs.compactMap { albumLookup[$0] },
            recentlyAdded: addedIDs.compactMap { albumLookup[$0] },
            rediscover: rediscoverIDs.compactMap { albumLookup[$0] },
            artists: buildHomeArtistEntities(topArtists: topArtists, artistSignals: artistSignals)
        )
    }

    nonisolated private func makeHomeTrackSignals(from rows: [DatabaseManager.HomeFeedSignalRow]) -> [HomeTrackSignal] {
        rows.map { row in
            HomeTrackSignal(
                albumId: row.albumId,
                artistName: row.artist,
                playCount: row.playCount,
                lastPlayedDate: row.lastPlayedDate,
                dateAdded: row.dateAdded,
                isFavorite: row.isFavorite
            )
        }
    }

    // Rank Favorite Artists using canonical normalized artist identities
    // (splits collaborations like "A feat. B" and respects artist merges)
    // so tapping a tile always resolves to a populated ArtistPage and pins match.
    nonisolated private func makeArtistSignals(
        from rows: [DatabaseManager.HomeFeedSignalRow],
        canonicalByTrack: [Int64: [String]]
    ) -> [HomeTrackSignal] {
        rows.flatMap { row -> [HomeTrackSignal] in
            let names: [String]
            if let canonical = canonicalByTrack[row.trackId], !canonical.isEmpty {
                names = canonical
            } else {
                names = [row.artist]
            }
            return names.map { canonicalName in
                HomeTrackSignal(
                    albumId: row.albumId,
                    artistName: canonicalName,
                    playCount: row.playCount,
                    lastPlayedDate: row.lastPlayedDate,
                    dateAdded: row.dateAdded,
                    isFavorite: row.isFavorite
                )
            }
        }
    }

    nonisolated private func buildHomeAlbumLookup(
        from rows: [DatabaseManager.HomeFeedSignalRow],
        neededAlbumIDs: [Int64],
        trackCountsByAlbumID: [Int64: Int]
    ) -> [Int64: AlbumEntity] {
        var countsByAlbum: [Int64: Int] = [:]
        for row in rows {
            if let albumId = row.albumId {
                countsByAlbum[albumId, default: 0] += 1
            }
        }

        let metaByAlbum = databaseManager.getHomeFeedAlbumMetadata(albumIDs: neededAlbumIDs)
        var lookup: [Int64: AlbumEntity] = [:]
        lookup.reserveCapacity(metaByAlbum.count)
        for (albumId, meta) in metaByAlbum {
            lookup[albumId] = AlbumEntity(
                name: meta.title,
                trackCount: trackCountsByAlbumID[albumId] ?? countsByAlbum[albumId] ?? 1,
                artworkData: meta.artworkData,
                artworkThumbnail: meta.artworkThumbnail,
                albumId: albumId,
                year: meta.year,
                artistName: meta.artistName
            )
        }
        return lookup
    }

    nonisolated private func buildHomeArtistEntities(
        topArtists: [String],
        artistSignals: [HomeTrackSignal]
    ) -> [ArtistEntity] {
        var trackCountsByArtist: [String: Int] = [:]
        for signal in artistSignals {
            trackCountsByArtist[signal.artistName, default: 0] += 1
        }
        let thumbnailsByName = databaseManager.getArtistArtworkThumbnails(names: topArtists)
        return topArtists.map { name in
            ArtistEntity(
                name: name,
                trackCount: trackCountsByArtist[name] ?? 0,
                artworkData: nil,
                artworkThumbnail: thumbnailsByName[name]
            )
        }
    }
}
