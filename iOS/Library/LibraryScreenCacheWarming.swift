//
//  LibraryScreenCacheWarming.swift
//  Petrichor
//
//  Off-screen shelf/list warming and bounded artwork pre-decoding for LibraryScreenCache.
//

import SwiftUI

extension LibraryScreenCache {
    /// Prepare the first Discover frame before the tab can be selected.
    func prepareDiscover(_ library: LibraryManager) async {
        let revision = library.libraryRevision
        await joinPreparation("discover-\(revision)-\(trackRevision)") {
            await self.runDiscoverPreparation(library, revision: revision)
        }
    }

    private func runDiscoverPreparation(_ library: LibraryManager, revision: Int) async {
        await library.loadDiscoverTracks(populateArtwork: false)
        let rows = library.discoverTracks
        let selectionDate = library.discoverLastUpdated
        await Self.decode(Self.mosaicDecodes(rows) + Self.rowDecodes(rows, database: library.databaseManager))
        guard library.libraryRevision == revision,
              library.discoverLastUpdated == selectionDate else { return }
        store(
            Tracks(rows: rows, sections: [IndexedSection(key: "", items: rows)]),
            identity: AnyHashable(selectionDate),
            revision: revision
        )
    }

    static func playlistPreviewIdentity(_ playlists: [Playlist], revision: Int, trackRevision: Int) -> String {
        let parts = playlists.map {
            "\($0.id)-\($0.dateModified.timeIntervalSince1970)-\($0.trackCount)-\($0.name)"
        }
        return "\(revision)-\(trackRevision)-" + parts.joined(separator: "|")
    }

    /// Publish preview data and decoded covers together. The root owns this
    /// preparation so entering Playlists does not start its first database read.
    func preparePlaylistPreviews(_ playlists: [Playlist], library: LibraryManager) async {
        let revision = library.libraryRevision
        let currentTrackRevision = trackRevision
        let identity = Self.playlistPreviewIdentity(playlists, revision: revision, trackRevision: currentTrackRevision)
        guard playlistPreviewIdentity != identity else { return }
        await joinPreparation("previews-\(identity)") {
            await self.runPlaylistPreviewPreparation(
                playlists,
                library: library,
                identity: identity,
                revision: revision,
                trackRevision: currentTrackRevision
            )
        }
    }

    private func runPlaylistPreviewPreparation(
        _ playlists: [Playlist],
        library: LibraryManager,
        identity: String,
        revision: Int,
        trackRevision: Int
    ) async {
        let previews = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: playlists.compactMap { playlist -> (UUID, [Track])? in
                guard playlist.coverArtworkData == nil, PlaylistCover.of(playlist) == nil else { return nil }
                return (playlist.id, library.getPlaylistPreviewTracks(playlist, limit: 4))
            })
        }.value
        // Every playlist's covers go through one bounded queue: decoding the
        // mosaics one playlist after another was the longest part of launch.
        await Self.decode(playlists.flatMap { playlist -> [ArtworkDecode] in
            if let data = playlist.coverArtworkData {
                return [ArtworkDecode(data: data, cacheKey: ArtworkCacheKey.playlist(playlist.id), maxPixelSize: 180)]
            }
            return previews[playlist.id].map(Self.mosaicDecodes) ?? []
        })
        guard library.libraryRevision == revision,
              self.trackRevision == trackRevision else { return }
        applyPlaylistPreviews(previews, identity: identity)
    }

    /// Serially warms a small bounded set of playlists at `.utility` priority so
    /// the most prominent playlists open warm without triggering the per-row
    /// thundering herd in `PlaylistsTabView`.
    func warmTopPlaylists(
        _ playlists: [Playlist],
        library: LibraryManager,
        manager: PlaylistManager,
        limit: Int = 4
    ) async {
        let candidates = playlists
            .filter { $0.type == .regular && !PlaylistSource.isHidden($0) && $0.tracks.isEmpty && $0.trackCount > 0 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(limit)
        for playlist in candidates {
            guard !Task.isCancelled else { return }
            await preparePlaylist(playlist, library: library, manager: manager)
        }
    }

    /// Called by the parent while the destination is still off-screen.
    func preparePlaylist(_ playlist: Playlist, library: LibraryManager, manager: PlaylistManager) async {
        guard !Task.isCancelled else { return }
        let revision = library.libraryRevision
        if playlist.tracks.isEmpty {
            if playlist.type == .smart {
                await manager.loadSmartPlaylistTracks(playlist)
            } else {
                await manager.loadPlaylistTracks(for: playlist.id)
            }
        }
        guard !Task.isCancelled, library.libraryRevision == revision,
              let current = manager.playlists.first(where: { $0.id == playlist.id }),
              current.dateModified == playlist.dateModified,
              !current.tracks.isEmpty || current.trackCount == 0 else { return }
        let rows = current.tracks
        let cover = current.coverArtworkData.map {
            ArtworkDecode(data: $0, cacheKey: ArtworkCacheKey.playlist(current.id), maxPixelSize: 180)
        }
        await Self.decode(
            [cover].compactMap(\.self) + Self.mosaicDecodes(rows) + Self.rowDecodes(rows, database: library.databaseManager)
        )
    }

    func prepareLibrary(_ library: LibraryManager) async {
        guard !Task.isCancelled else { return }
        let revision = library.libraryRevision
        let currentTrackRevision = trackRevision
        if trackList("all-tracks", revision: revision) == nil {
            let snapshot = await Task.detached(priority: .utility) {
                let rows = library.getAllTracks()
                return Tracks(rows: rows, sections: Self.titleSections(rows))
            }.value
            await Self.prepareArtwork(snapshot.sections.flatMap(\.items), database: library.databaseManager)
            guard !Task.isCancelled, library.libraryRevision == revision,
                  self.trackRevision == currentTrackRevision else { return }
            store(snapshot, identity: "all-tracks", revision: revision)
        }
        for type in LibraryFilterType.allCases {
            guard !Task.isCancelled, library.libraryRevision == revision else { return }
            _ = await prepareCategory(type, library: library)
        }
    }

    func prepareCategory(_ type: LibraryFilterType, library: LibraryManager) async -> Category? {
        guard !Task.isCancelled else { return nil }
        let revision = library.libraryRevision
        if let cached = category(type, revision: revision) { return cached }
        let fetched = await library.libraryFilterItems(for: type)
        let snapshot = await Task.detached(priority: .utility) {
            let items = fetched.sorted {
                if type == .years { return (Int($0.name.prefix(4)) ?? Int.min) > (Int($1.name.prefix(4)) ?? Int.min) }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            var sections = IndexedListSectionFactory.sections(from: items) {
                IndexedListSectionFactory.sectionKey(for: $0.name)
            }
            if type == .years { sections.sort { $0.key > $1.key } }
            return Category(items: items, sections: sections)
        }.value

        let decodes = Self.categoryArtworkDecodes(for: snapshot, type: type, database: library.databaseManager)
        await Self.decode(decodes)
        guard !Task.isCancelled, library.libraryRevision == revision else { return nil }
        store(snapshot, type: type, revision: revision)
        return snapshot
    }

    private static func categoryArtworkDecodes(
        for snapshot: Category,
        type: LibraryFilterType,
        database: DatabaseManager
    ) -> [ArtworkDecode] {
        let visible = type == .albums ? snapshot.items : snapshot.sections.flatMap(\.items)
        return visible.prefix(visibleArtworkLimit).compactMap { item in
            if type == .albums, let albumID = item.albumId {
                return ArtworkDecode(
                    cacheKey: ArtworkCacheKey.album(albumID),
                    maxPixelSize: 600,
                    loader: ArtworkDataLoader { database.getAlbumArtworkThumbnail(albumId: albumID) }
                )
            }
            if type == .artists {
                return ArtworkDecode(
                    cacheKey: ArtworkCacheKey.artist(item.name),
                    maxPixelSize: 180,
                    loader: ArtworkDataLoader { database.getArtistArtworkThumbnail(name: item.name) }
                )
            }
            return nil
        }
    }

    nonisolated static func titleSections(_ rows: [Track]) -> [IndexedSection<Track>] {
        IndexedListSectionFactory.sections(from: rows) {
            IndexedListSectionFactory.sectionKey(for: $0.title)
        }
    }

    /// Decodes `jobs` a few at a time, stopping early on cancellation.
    static func decode(_ jobs: [ArtworkDecode], width: Int = 4) async {
        await withTaskGroup(of: Void.self) { group in
            for (index, job) in jobs.enumerated() {
                guard !Task.isCancelled else { return }
                if index >= width { await group.next() }
                group.addTask {
                    await ArtworkTile.prewarm(
                        data: job.data,
                        cacheKey: job.cacheKey,
                        maxPixelSize: job.maxPixelSize,
                        loader: job.loader
                    )
                }
            }
        }
    }

    static func mosaicDecodes(_ rows: [Track]) -> [ArtworkDecode] {
        PlaylistCover.mosaicCovers(from: rows).map {
            ArtworkDecode(data: $0, cacheKey: ArtworkTile.dataCacheKey($0), maxPixelSize: 180)
        }
    }

    static func rowDecodes(_ rows: [Track], database: DatabaseManager) -> [ArtworkDecode] {
        var seenKeys = Set<String>()
        return rows.prefix(visibleArtworkLimit).compactMap { track in
            guard let key = ArtworkDataLoader.cacheKey(albumId: track.albumId, trackId: track.trackId),
                  seenKeys.insert(key).inserted else { return nil }
            let loader = track.trackId.flatMap {
                ArtworkDataLoader.trackListArtwork(
                    database: database,
                    albumId: track.albumId,
                    trackId: $0,
                    hasDisplayArtwork: track.displayArtwork != nil
                )
            }
            return ArtworkDecode(data: track.displayArtwork, cacheKey: key, maxPixelSize: 144, loader: loader)
        }
    }

    static func prepareArtwork(_ rows: [Track], database: DatabaseManager) async {
        await decode(rowDecodes(rows, database: database))
    }
}
