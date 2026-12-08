import Foundation

struct HomeFeedQueryResult {
    let heavyRotation: [AlbumEntity]
    let recentlyAdded: [AlbumEntity]
    let rediscover: [AlbumEntity]
    let artists: [ArtistEntity]
}

extension LibraryManager {
    /// Computes offline Home shelves (Heavy Rotation, Recently Added, Rediscover,
    /// and Favorite Artists) in one lightweight pass over the library database.
    nonisolated func homeFeedAlbumsAndArtists(
        excludingFromHeavy: Set<Int64>,
        trackCountsByAlbumID: [Int64: Int],
        now: Date = Date()
    ) -> HomeFeedQueryResult {
        let allTracks = getAllTracks()
        guard !allTracks.isEmpty else {
            return HomeFeedQueryResult(heavyRotation: [], recentlyAdded: [], rediscover: [], artists: [])
        }

        let canonicalArtistsByTrack = databaseManager.getCanonicalArtistNamesByTrackID()
        let signals = makeHomeTrackSignals(from: allTracks)
        let artistSignals = makeArtistSignals(from: allTracks, canonicalByTrack: canonicalArtistsByTrack)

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

        let neededAlbumIDs = Set(heavyIDs + addedIDs + rediscoverIDs)
        let albumLookup = buildHomeAlbumLookup(
            from: allTracks,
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

    nonisolated private func makeHomeTrackSignals(from tracks: [Track]) -> [HomeTrackSignal] {
        tracks.map { track in
            HomeTrackSignal(
                albumId: track.albumId,
                artistName: track.artist,
                playCount: track.playCount,
                lastPlayedDate: track.lastPlayedDate,
                dateAdded: track.dateAdded,
                isFavorite: track.isFavorite
            )
        }
    }

    // Rank Favorite Artists using canonical normalized artist identities
    // (splits collaborations like "A feat. B" and respects artist merges)
    // so tapping a tile always resolves to a populated ArtistPage and pins match.
    nonisolated private func makeArtistSignals(
        from tracks: [Track],
        canonicalByTrack: [Int64: [String]]
    ) -> [HomeTrackSignal] {
        tracks.flatMap { track -> [HomeTrackSignal] in
            let names: [String]
            if let trackId = track.trackId, let canonical = canonicalByTrack[trackId], !canonical.isEmpty {
                names = canonical
            } else {
                names = [track.artist]
            }
            return names.map { canonicalName in
                HomeTrackSignal(
                    albumId: track.albumId,
                    artistName: canonicalName,
                    playCount: track.playCount,
                    lastPlayedDate: track.lastPlayedDate,
                    dateAdded: track.dateAdded,
                    isFavorite: track.isFavorite
                )
            }
        }
    }

    nonisolated private func buildHomeAlbumLookup(
        from tracks: [Track],
        neededAlbumIDs: Set<Int64>,
        trackCountsByAlbumID: [Int64: Int]
    ) -> [Int64: AlbumEntity] {
        var representativeByAlbum: [Int64: Track] = [:]
        var countsByAlbum: [Int64: Int] = [:]
        for track in tracks {
            guard let albumId = track.albumId else { continue }
            countsByAlbum[albumId, default: 0] += 1
            if neededAlbumIDs.contains(albumId), representativeByAlbum[albumId] == nil {
                representativeByAlbum[albumId] = track
            }
        }

        var sampleTracks = Array(representativeByAlbum.values)
        databaseManager.populateAlbumArtworkThumbnailsForTracks(&sampleTracks)

        var lookup: [Int64: AlbumEntity] = [:]
        for sample in sampleTracks {
            guard let albumId = sample.albumId else { continue }
            lookup[albumId] = AlbumEntity(
                name: sample.album,
                trackCount: trackCountsByAlbumID[albumId] ?? countsByAlbum[albumId] ?? 1,
                artworkData: sample.albumArtworkData,
                artworkThumbnail: sample.albumArtworkThumbnail,
                albumId: albumId,
                year: sample.year,
                artistName: sample.albumArtist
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
        return topArtists.map { name in
            let thumb = databaseManager.getArtistArtworkThumbnail(name: name)
            return ArtistEntity(
                name: name,
                trackCount: trackCountsByArtist[name] ?? 0,
                artworkData: nil,
                artworkThumbnail: thumb
            )
        }
    }
}
