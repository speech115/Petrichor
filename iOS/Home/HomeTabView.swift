//
// HomeTabView (iOS)
//
// Apple Music-style Home built purely from the local library:
// 1. Pinned at the top — Favorite Songs always holds slot 1, alongside up to
//    five user-pinned playlists, albums, or artists.
// 2. Top Picks — tall editorial cards (Discover Mix, Heavy Rotation, Rediscover).
// 3. Recently Played, Heavy Rotation, Recently Added, Rediscover,
//    Favorite Artists (circular portraits), and Your Playlists.
//

import SwiftUI

struct HomeTabView: View {
    @EnvironmentObject private var libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    @ObservedObject private var playlistMetadata: PlaylistMetadataObservation

    @Binding var path: [LibraryDestination]
    @Binding var showingSettings: Bool

    @State private var pinStore = HomePinStore.shared

    @State private var showingAddMusic = false
    @State private var recentAlbums = LibraryScreenCache.shared.recentAlbums ?? []
    @State private var homeFeed = LibraryScreenCache.shared.homeFeed
    @State private var loadTask: Task<Void, Never>?
    @Namespace private var zoomNamespace

    init(
        playlistManager: PlaylistManager,
        playbackManager: PlaybackManager,
        path: Binding<[LibraryDestination]>,
        showingSettings: Binding<Bool>
    ) {
        self.playlistManager = playlistManager
        self.playbackManager = playbackManager
        playlistMetadata = playlistManager.metadataObservation
        _path = path
        _showingSettings = showingSettings
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                homeShelvesContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rootTitle(String(localized: "Home"))
            .toolbar {
                SettingsToolbarItem(showingSettings: $showingSettings)
            }
            .navigationDestination(for: LibraryDestination.self) { destination in
                destinationView(destination)
            }
            .overlay {
                if isEmpty, libraryManager.shouldShowMainUI {
                    noMusicOverlay
                }
            }
            .sheet(isPresented: $showingAddMusic) { AddMusicSheet() }
            .onAppear(perform: scheduleLoad)
            .onChange(of: libraryManager.libraryRevision) { _, _ in scheduleLoad() }
            .onChange(of: libraryManager.entitiesLoaded) { _, _ in scheduleLoad() }
            .onDisappear { loadTask?.cancel() }
        }
    }

    private var homeShelvesContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !isEmpty {
                HomePinnedSection(
                    pinStore: pinStore,
                    favorites: smartPlaylist(DefaultPlaylists.favorites),
                    playlists: playlistMetadata.playlists,
                    albums: libraryManager.albumEntities,
                    artists: libraryManager.artistEntities,
                    zoomNamespace: zoomNamespace
                )
            }

            if !topPicks.isEmpty {
                HomeTopPicksShelf(items: topPicks, zoomNamespace: zoomNamespace)
            }

            if !recentAlbums.isEmpty {
                RecentAlbumsShelf(
                    title: String(localized: "Recently Played"),
                    albums: recentAlbums,
                    headerValue: smartPlaylistID(DefaultPlaylists.recentlyPlayed),
                    zoomNamespace: zoomNamespace
                )
            }

            if let heavy = homeFeed?.heavyRotation, !heavy.isEmpty {
                RecentAlbumsShelf(
                    title: String(localized: "Heavy Rotation"),
                    albums: heavy,
                    headerValue: smartPlaylistID(DefaultPlaylists.mostPlayed),
                    zoomNamespace: zoomNamespace
                )
            }

            if let recentlyAdded = homeFeed?.recentlyAdded, !recentlyAdded.isEmpty {
                RecentAlbumsShelf(
                    title: String(localized: "Recently Added"),
                    albums: recentlyAdded,
                    zoomNamespace: zoomNamespace
                )
            }

            if let rediscover = homeFeed?.rediscover, !rediscover.isEmpty {
                RecentAlbumsShelf(
                    title: String(localized: "Rediscover"),
                    albums: rediscover,
                    zoomNamespace: zoomNamespace
                )
            }

            if let artists = homeFeed?.favoriteArtists, !artists.isEmpty {
                HomeArtistsShelf(artists: artists)
            }

            if !homePlaylists.isEmpty {
                HomePlaylistsShelfHost(playlists: homePlaylists, zoomNamespace: zoomNamespace)
            }
        }
        .padding(.vertical, 8)
    }

    private var noMusicOverlay: some View {
        ContentUnavailableView {
            Label(String(localized: "No Music"), systemImage: Icons.musicNote)
        } description: {
            Text(String(localized: "Add music files to the Petrichor folder in the Files app"))
                .foregroundStyle(Color.secondaryText)
        } actions: {
            Button("Add Music") { showingAddMusic = true }
                .buttonStyle(.borderedProminent)
        }
    }

    private var isEmpty: Bool {
        libraryManager.countsLoaded && libraryManager.totalTrackCount == 0
    }

    // MARK: - Top Picks Editorial Cards

    private var topPicks: [HomeTopPickItem] {
        var picks: [HomeTopPickItem] = []

        if !libraryManager.discoverTracks.isEmpty {
            let tracks = libraryManager.discoverTracks
            picks.append(HomeTopPickItem(
                id: "pick.discover",
                eyebrow: String(localized: "Made for You"),
                title: String(localized: "Discover Mix"),
                subtitle: TrackCountText.songs(tracks.count),
                artwork: .mosaic(PlaylistCover.mosaicCovers(from: tracks)),
                destination: nil,
                zoomID: nil
            ) { playlistManager.playLibrary(tracks) })
        }

        if let topHeavy = homeFeed?.heavyRotation.first ?? recentAlbums.first {
            picks.append(HomeTopPickItem(
                id: "pick.heavy.\(topHeavy.id)",
                eyebrow: String(localized: "Heavy Rotation"),
                title: topHeavy.displayName,
                subtitle: topHeavy.artistName ?? TrackCountText.songs(topHeavy.trackCount),
                artwork: .album(topHeavy),
                destination: .album(topHeavy),
                zoomID: .album(topHeavy.id)
            ) { playAlbum(topHeavy) })
        }

        if let rediscover = homeFeed?.rediscover.first {
            picks.append(HomeTopPickItem(
                id: "pick.rediscover.\(rediscover.id)",
                eyebrow: String(localized: "Rediscover"),
                title: rediscover.displayName,
                subtitle: rediscover.artistName ?? TrackCountText.songs(rediscover.trackCount),
                artwork: .album(rediscover),
                destination: .album(rediscover),
                zoomID: .album(rediscover.id)
            ) { playAlbum(rediscover) })
        }

        return picks
    }

    private var homePlaylists: [Playlist] {
        Array(
            playlistMetadata.playlists
                .filter { $0.type == .regular && !PlaylistSource.isHidden($0) && $0.trackCount > 0 }
                .sorted { $0.dateModified > $1.dateModified }
                .prefix(12)
        )
    }

    private func playAlbum(_ album: AlbumEntity) {
        let libraryManager = libraryManager
        Task {
            let tracks = await Task.detached(priority: .userInitiated) {
                libraryManager.getTracksForAlbum(album)
            }.value
            guard !tracks.isEmpty else { return }
            playlistManager.playLibrary(tracks)
        }
    }

    private func smartPlaylist(_ name: String) -> Playlist? {
        playlistMetadata.playlists.first { $0.type == .smart && $0.name == name }
    }

    private func smartPlaylistID(_ name: String) -> UUID? {
        smartPlaylist(name)?.id
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destinationView(_ destination: LibraryDestination) -> some View {
        switch destination {
        case .category(let filterType):
            CategoryItemsView(filterType: filterType, zoomNamespace: zoomNamespace)
        case .tracks(let item):
            TrackListView(filterItem: item)
        case .allTracks:
            TrackListView(filterItem: nil)
        case .artist(let name):
            ArtistPage(artistName: name, zoomNamespace: zoomNamespace)
        case .album(let album):
            AlbumPage(album: album, zoomNamespace: zoomNamespace)
                .detailZoomDestination(.album(album.id), in: zoomNamespace)
        case .playlist(let playlistID):
            PlaylistDetailScreen(
                playlistID: playlistID,
                playlistManager: playlistManager,
                playbackManager: playbackManager
            )
            .detailZoomDestination(.playlist(playlistID), in: zoomNamespace)
        }
    }

    // MARK: - Loading

    private func scheduleLoad() {
        loadTask?.cancel()
        loadTask = Task {
            await load()
        }
    }

    private func load() async {
        if playlistManager.playlists.isEmpty {
            playlistManager.loadPlaylists()
        }

        if let albums = await LibraryScreenCache.shared.prepareRecentAlbums(libraryManager),
           !Task.isCancelled,
           albums.map(\.id) != recentAlbums.map(\.id) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                recentAlbums = albums
            }
        }

        if let feed = await LibraryScreenCache.shared.prepareHomeFeed(libraryManager),
           !Task.isCancelled,
           !Self.sameHomeFeed(feed, homeFeed) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                homeFeed = feed
            }
        }
    }

    private static func sameHomeFeed(
        _ lhs: LibraryScreenCache.HomeFeed,
        _ rhs: LibraryScreenCache.HomeFeed?
    ) -> Bool {
        guard let rhs else { return false }
        return lhs.heavyRotation.map(\.id) == rhs.heavyRotation.map(\.id)
            && lhs.recentlyAdded.map(\.id) == rhs.recentlyAdded.map(\.id)
            && lhs.rediscover.map(\.id) == rhs.rediscover.map(\.id)
            && lhs.favoriteArtists.map(\.id) == rhs.favoriteArtists.map(\.id)
    }
}
