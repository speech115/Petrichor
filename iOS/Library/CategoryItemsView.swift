//
// CategoryItemsView (iOS)
//
// One category's items (artists, albums, genres, release years). Artists get
// a list with circular thumbnails, albums a 2-column card grid with covers,
// genres and years the plain alphabet-indexed list. Artists and albums push
// to their detail pages, genres and years to the item's track list. The
// album grid opens with Play / Shuffle over every album, as Apple Music's.
//

import SwiftUI

struct CategoryItemsView: View {
    @EnvironmentObject private var libraryManager: LibraryManager
    @EnvironmentObject private var playlistManager: PlaylistManager
    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    let filterType: LibraryFilterType
    let zoomNamespace: Namespace.ID

    @State private var snapshot: LibraryScreenCache.Category?
    @State private var albumLookup = LibraryNavigation.AlbumLookup(albums: [])

    private var presentation: LibraryScreenCache.Category? {
        snapshot ?? LibraryScreenCache.shared.category(filterType, revision: libraryManager.libraryRevision)
    }
    private var items: [LibraryFilterItem] { presentation?.items ?? [] }
    private var sections: [IndexedSection<LibraryFilterItem>] { presentation?.sections ?? [] }
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if filterType == .albums {
                albumsGrid
            } else {
                IndexedList(
                    sections: sections,
                    bottomClearance: IndexedListSectionFactory.floatingTabBarClearance(for: dynamicTypeSize)
                ) { item in
                    NavigationLink(value: destination(for: item)) {
                        row(for: item)
                    }
                }
            }
        }
        .navigationTitle(filterType.pluralDisplayName)
        .toolbarTitleDisplayMode(.inline)
        .task(id: ReloadKey(type: filterType, revision: libraryManager.libraryRevision, entitiesLoaded: libraryManager.entitiesLoaded)) {
            refreshAlbumLookup()
            await reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
            refreshAlbumLookup()
        }
        .overlay {
            if hasLoaded, items.isEmpty, libraryManager.shouldShowMainUI {
                ContentUnavailableView(
                    filterType.emptyStateMessage,
                    systemImage: Icons.musicNote
                )
            }
        }
    }

    // MARK: - Albums Grid

    private var albumsGrid: some View {
        ScrollView {
            PlayShuffleRow(
                onPlay: { playAllAlbums(shuffled: false) },
                onShuffle: { playAllAlbums(shuffled: true) },
                playDisabled: items.isEmpty
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 16),
                    GridItem(.flexible(), spacing: 16)
                ],
                spacing: 16
            ) {
                ForEach(items) { item in
                    let resolved = albumLookup.isEmpty
                        ? LibraryNavigation.albumEntity(for: item, libraryManager: libraryManager)
                        : albumLookup.albumEntity(for: item)
                    let album = resolved ?? AlbumEntity(name: item.name, trackCount: item.count)
                    NavigationLink(value: LibraryDestination.album(album)) {
                        AlbumGridCard(
                            item: item,
                            artworkLoader: albumArtworkLoader(for: item.albumId)
                        )
                        .detailZoomSource(.album(album.id), in: zoomNamespace, cornerRadius: 10)
                    }
                    .buttonStyle(.plain)
                    .albumContextMenu(album)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    /// Every album's tracks in grid order (the card's position, then disc and
    /// track), loaded only when pressed. Position, not title: albums sharing a
    /// title are distinct cards and must not interleave.
    private func playAllAlbums(shuffled: Bool) {
        let libraryManager = libraryManager
        let position = Dictionary(
            items.enumerated().compactMap { index, item in item.albumId.map { ($0, index) } }
        ) { first, _ in first }
        Task {
            let tracks = await Task.detached(priority: .userInitiated) {
                libraryManager.getAllTracks().sorted { lhs, rhs in
                    let left = lhs.albumId.flatMap { position[$0] } ?? Int.max
                    let right = rhs.albumId.flatMap { position[$0] } ?? Int.max
                    if left != right { return left < right }
                    let byAlbum = lhs.album.localizedStandardCompare(rhs.album)
                    if byAlbum != .orderedSame { return byAlbum == .orderedAscending }
                    return (lhs.discNumber ?? 1, lhs.trackNumber ?? 0) < (rhs.discNumber ?? 1, rhs.trackNumber ?? 0)
                }
            }.value
            guard !tracks.isEmpty else { return }
            if shuffled {
                playlistManager.shuffleLibrary(tracks)
            } else {
                playlistManager.playLibrary(tracks)
            }
        }
    }

    /// Artists and albums get their detail pages; genres and years keep the
    /// plain track list. Resolved by the shared `LibraryNavigation`.
    private func destination(for item: LibraryFilterItem) -> LibraryDestination {
        LibraryNavigation.destination(for: filterType, item: item, libraryManager: libraryManager)
    }

    private func refreshAlbumLookup() {
        guard filterType == .albums else { return }
        albumLookup = LibraryNavigation.AlbumLookup(albums: libraryManager.albumEntities)
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(for item: LibraryFilterItem) -> some View {
        switch filterType {
        case .artists:
            HStack(spacing: 12) {
                ArtworkTile(
                    data: nil,
                    cacheKey: ArtworkCacheKey.artist(item.name),
                    cornerRadius: 22,
                    loader: artistArtworkLoader(for: item.name)
                )
                    .frame(width: 44, height: 44)
                textRow(item)
            }
        default:
            textRow(item)
        }
    }

    private func textRow(_ item: LibraryFilterItem) -> some View {
        HStack {
            Text(item.name)
            Spacer()
            Text("\(item.count)")
                .foregroundColor(.secondary)
                // Sighted users read the bare number against the list; VoiceOver got "_, 1".
                .accessibilityLabel(TrackCountText.songs(item.count))
        }
    }

    private struct ReloadKey: Equatable {
        let type: LibraryFilterType
        let revision: Int
        let entitiesLoaded: Bool
    }

    /// The query (a GROUP BY over the whole library on a cold cache), the
    /// sort and the sectioning all run off the main actor.
    private func reload() async {
        guard let prepared = await LibraryScreenCache.shared.prepareCategory(filterType, library: libraryManager),
              !Task.isCancelled else { return }
        snapshot = prepared
        hasLoaded = true
    }

    private func artistArtworkLoader(for name: String) -> ArtworkDataLoader {
        let database = libraryManager.databaseManager
        return ArtworkDataLoader { database.getArtistArtworkThumbnail(name: name) }
    }

    private func albumArtworkLoader(for albumId: Int64?) -> ArtworkDataLoader? {
        guard let albumId else { return nil }
        let database = libraryManager.databaseManager
        return ArtworkDataLoader { database.getAlbumArtworkThumbnail(albumId: albumId) }
    }
}

// MARK: - Album Grid Card

private struct AlbumGridCard: View {
    let item: LibraryFilterItem
    let artworkLoader: ArtworkDataLoader?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkTile(
                data: nil,
                cacheKey: item.albumId.map(ArtworkCacheKey.album),
                cornerRadius: 10,
                iconSize: 28,
                maxPixelSize: 600,
                loader: artworkLoader,
                // The card's name and count sit right below the cover.
            )
                .aspectRatio(1, contentMode: .fit)

            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            Text(TrackCountText.songs(item.count))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
