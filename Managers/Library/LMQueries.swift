//
// LibraryManager class extension
//
// This extension contains methods querying tracks across Library,
// the methods internally use DatabaseManager methods to work with database.
//

import Foundation

extension LibraryManager {
    // MARK: - List Read Wrappers
    //
    // The seam between views and the database: screens phrase their need
    // ("all tracks", "album tracks") in these wrappers and never name
    // DatabaseManager. List rows arrive without artwork payloads — visible
    // `ArtworkTile` loaders fetch thumbnails as they appear. The display-size
    // BLOB pass stays inside the database for detail/playback only.

    nonisolated func getTracksBy(filterType: LibraryFilterType, value: String, albumId: Int64? = nil) -> [Track] {
        if filterType.usesMultiArtistParsing && value != filterType.unknownPlaceholder {
            return databaseManager.getTracksByFilterTypeContaining(filterType, value: value)
        }
        return databaseManager.getTracksByFilterType(
            filterType,
            value: value,
            albumId: albumId,
            populateArtwork: false
        )
    }

    nonisolated func getAllTracks() -> [Track] {
        databaseManager.getAllTracks(populateArtwork: false)
    }

    /// `nonisolated`: touches only the `Sendable` `databaseManager`, so screens that
    /// detach this off the main actor to avoid blocking on a large query don't need
    /// to hop back just to make the call.
    nonisolated func getTracksForArtist(_ name: String) -> [Track] {
        databaseManager.getTracksForArtistEntity(name, populateArtwork: false)
    }

    /// `nonisolated`: see `getTracksForArtist` above.
    nonisolated func getTracksForAlbum(_ album: AlbumEntity) -> [Track] {
        databaseManager.getTracksForAlbumEntity(album, populateArtwork: false)
    }

    /// `nonisolated`: see `getTracksForArtist` above.
    nonisolated func getArtistArtworkAndBio(for name: String) -> (artworkData: Data?, bio: String?) {
        databaseManager.getArtistArtworkAndBio(for: name)
    }

    func getArtistId(for name: String) -> Int64? {
        databaseManager.getArtistId(for: name)
    }

    /// `nonisolated`: see `getTracksForArtist` above.
    nonisolated func getRecentlyPlayedTracks(limit: Int = 10, populateArtwork: Bool = true) -> [Track] {
        databaseManager.getRecentlyPlayedTracks(limit: limit, populateArtwork: populateArtwork)
    }

    /// Albums of the recently played tracks, most recent first, for the Home shelf on
    /// both platforms. Tracks are grouped by album id in first-occurrence order; tracks
    /// without an album are skipped. Counts from `trackCountsByAlbumID` (the entity
    /// cache) win over the grouped subset, so an opened album shows its real count.
    /// `nonisolated`: see `getTracksForArtist` above.
    nonisolated func recentlyPlayedAlbums(
        fetchLimit: Int = 100,
        albumLimit: Int = 10,
        trackCountsByAlbumID: [Int64: Int]
    ) -> [AlbumEntity] {
        let recent = getRecentlyPlayedTracks(limit: fetchLimit, populateArtwork: false)
        var order: [Int64] = []
        var grouped: [Int64: [Track]] = [:]
        for track in recent {
            guard let albumId = track.albumId else { continue }
            if grouped[albumId] == nil {
                guard order.count < albumLimit else { continue }
                order.append(albumId)
            }
            grouped[albumId, default: []].append(track)
        }
        var tracks = order.flatMap { grouped[$0] ?? [] }
        databaseManager.populateAlbumArtworkThumbnailsForTracks(&tracks)
        let withArtwork = Dictionary(grouping: tracks) { $0.albumId ?? 0 }
        return order.compactMap { albumId in
            guard let tracks = withArtwork[albumId], let first = tracks.first else { return nil }
            return AlbumEntity(
                name: first.album,
                trackCount: trackCountsByAlbumID[albumId] ?? tracks.count,
                artworkData: tracks.first { $0.albumArtworkData != nil }?.albumArtworkData,
                artworkThumbnail: tracks.first { $0.albumArtworkThumbnail != nil }?.albumArtworkThumbnail,
                albumId: albumId,
                year: first.year,
                artistName: first.albumArtist
            )
        }
    }

    /// Computes offline Home shelves (Heavy Rotation, Recently Added, Rediscover,
    /// and Favorite Artists) in one lightweight pass over the library database.
    nonisolated func homeFeedAlbumsAndArtists(
        excludingFromHeavy: Set<Int64>,
        trackCountsByAlbumID: [Int64: Int],
        now: Date = Date()
    ) -> (heavyRotation: [AlbumEntity], recentlyAdded: [AlbumEntity], rediscover: [AlbumEntity], artists: [ArtistEntity]) {
        let allTracks = getAllTracks()
        guard !allTracks.isEmpty else {
            return ([], [], [], [])
        }

        let canonicalArtistsByTrack = databaseManager.getCanonicalArtistNamesByTrackID()
        let signals = allTracks.map { track in
            HomeTrackSignal(
                albumId: track.albumId,
                artistName: track.artist,
                playCount: track.playCount,
                lastPlayedDate: track.lastPlayedDate,
                dateAdded: track.dateAdded,
                isFavorite: track.isFavorite
            )
        }
        // Rank Favorite Artists using canonical normalized artist identities
        // (splits collaborations like "A feat. B" and respects artist merges)
        // so tapping a tile always resolves to a populated ArtistPage and pins match.
        let artistSignals: [HomeTrackSignal] = allTracks.flatMap { track -> [HomeTrackSignal] in
            let names: [String]
            if let trackId = track.trackId, let canonical = canonicalArtistsByTrack[trackId], !canonical.isEmpty {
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

        let heavyIDs = HomeFeedBuilder.heavyRotationAlbumIDs(
            from: signals,
            excluding: excludingFromHeavy,
            limit: 10
        )
        let addedIDs = HomeFeedBuilder.recentlyAddedAlbumIDs(
            from: signals,
            limit: 10
        )
        let rediscoverIDs = HomeFeedBuilder.rediscoverAlbumIDs(
            from: signals,
            now: now,
            staleDays: 14,
            excluding: excludingFromHeavy,
            limit: 8
        )
        let topArtists = HomeFeedBuilder.topArtistNames(
            from: artistSignals,
            unknownPlaceholder: LibraryFilterType.artists.unknownPlaceholder,
            limit: 10
        )

        let neededAlbumIDs = Set(heavyIDs + addedIDs + rediscoverIDs)
        var representativeByAlbum: [Int64: Track] = [:]
        var countsByAlbum: [Int64: Int] = [:]
        for track in allTracks {
            guard let albumId = track.albumId else { continue }
            countsByAlbum[albumId, default: 0] += 1
            if neededAlbumIDs.contains(albumId), representativeByAlbum[albumId] == nil {
                representativeByAlbum[albumId] = track
            }
        }

        var sampleTracks = Array(representativeByAlbum.values)
        databaseManager.populateAlbumArtworkThumbnailsForTracks(&sampleTracks)
        let enrichedByAlbum = Dictionary(uniqueKeysWithValues: sampleTracks.compactMap { track in
            track.albumId.map { ($0, track) }
        })

        func makeAlbums(_ ids: [Int64]) -> [AlbumEntity] {
            ids.compactMap { albumId in
                guard let sample = enrichedByAlbum[albumId] else { return nil }
                return AlbumEntity(
                    name: sample.album,
                    trackCount: trackCountsByAlbumID[albumId] ?? countsByAlbum[albumId] ?? 1,
                    artworkData: sample.albumArtworkData,
                    artworkThumbnail: sample.albumArtworkThumbnail,
                    albumId: albumId,
                    year: sample.year,
                    artistName: sample.albumArtist
                )
            }
        }

        var trackCountsByArtist: [String: Int] = [:]
        for signal in artistSignals {
            trackCountsByArtist[signal.artistName, default: 0] += 1
        }
        let artistEntities = topArtists.map { name in
            let thumb = databaseManager.getArtistArtworkThumbnail(name: name)
            return ArtistEntity(
                name: name,
                trackCount: trackCountsByArtist[name] ?? 0,
                artworkData: nil,
                artworkThumbnail: thumb
            )
        }

        return (
            heavyRotation: makeAlbums(heavyIDs),
            recentlyAdded: makeAlbums(addedIDs),
            rediscover: makeAlbums(rediscoverIDs),
            artists: artistEntities
        )
    }

    /// `nonisolated`: see `getTracksForArtist` above.
    nonisolated func getPlaylistPreviewTracks(_ playlist: Playlist, limit: Int = 4) -> [Track] {
        databaseManager.getPlaylistPreviewTracks(playlist, limit: limit)
    }

    func getTotalDuration() -> Double {
        databaseManager.getTotalDuration()
    }

    func getTracksWithArtwork(byIds trackIds: [Int64]) -> [Track] {
        databaseManager.getTracksWithArtwork(byIds: trackIds)
    }

    /// Full-size artwork pass for the playlist editor's loaded rows (not a
    /// list: the editor reuses these tracks for collage artwork).
    func getPlaylistTracksFull(for playlistID: UUID) -> [Track] {
        databaseManager.loadTracksForPlaylist(playlistID)
    }

    func fullTrack(for track: Track) async throws -> FullTrack? {
        guard var loaded = try await track.fullTrack(using: databaseManager.dbQueue) else { return nil }
        databaseManager.populateAlbumArtworkForFullTrack(&loaded)
        return loaded
    }

    func updateArtistInfo(
        artistId: Int64,
        imageData: Data? = nil,
        imageUrl: String? = nil,
        imageSource: String? = nil,
        bio: String? = nil,
        bioSource: String? = nil
    ) {
        databaseManager.updateArtistInfo(
            artistId: artistId,
            imageData: imageData,
            imageUrl: imageUrl,
            imageSource: imageSource,
            bio: bio,
            bioSource: bioSource
        )
    }

    func deleteArtistImage(artistId: Int64) {
        databaseManager.deleteArtistImage(artistId: artistId)
    }

    @MainActor
    func cachedLyrics(for trackId: String) -> LyricsStore.Lyrics? {
        LyricsStore.shared.cachedLyrics(for: trackId)
    }

    @MainActor
    func lyrics(for track: Track, forceReload: Bool = false) async throws -> LyricsStore.Lyrics {
        try await LyricsStore.shared.lyrics(
            for: track,
            using: databaseManager.dbQueue,
            databaseManager: databaseManager,
            forceReload: forceReload
        )
    }

    func getLibraryFilterItems(for filterType: LibraryFilterType) -> [LibraryFilterItem] {
        if let cachedItems = cachedLibraryCategories[filterType] {
            Logger.info("Returning cached library filter items for \(filterType)")
            return cachedItems
        }

        let items = getLibraryFilterItemsFromDatabase(for: filterType)
        cachedLibraryCategories[filterType] = items

        return items
    }

    /// Serves the cache when warm and otherwise queries off-main. `getLibraryFilterItems`
    /// runs a full GROUP BY aggregation on a miss, which is a visible stall on a large library.
    func libraryFilterItems(for filterType: LibraryFilterType) async -> [LibraryFilterItem] {
        if let cached = await MainActor.run(body: { cachedLibraryCategories[filterType] }) {
            return cached
        }

        let items = await Task.detached(priority: .userInitiated) { [self] in
            getLibraryFilterItemsFromDatabase(for: filterType)
        }.value

        await MainActor.run { cachedLibraryCategories[filterType] = items }
        return items
    }

    /// Runs on every keystroke in the toolbar search field. The FTS query and
    /// its artwork read used to run here on the main thread (~40 ms a key on
    /// a 3,000-track library); now a newer keystroke cancels the older search.
    func updateSearchResults() {
        searchTask?.cancel()
        if globalSearchText.isEmpty {
            // When not searching, don't populate searchResults with all tracks
            searchResults = []
        } else {
            let query = globalSearchText
            searchTask = Task {
                let results = await search(query: query)
                guard !Task.isCancelled else { return }
                searchResults = results
            }
        }
    }

    /// Runs a search off the main thread. Matches arrive without artwork —
    /// visible rows fetch thumbnails themselves. The results go back to the
    /// caller rather than into `searchResults`, which library reloads reset
    /// through `updateSearchResults()`.
    func search(query: String) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        let databaseManager = databaseManager
        return await Task.detached(priority: .userInitiated) {
            LibrarySearch.searchTracks([], with: trimmed, populateArtwork: false, databaseManager: databaseManager)
        }.value
    }
}
