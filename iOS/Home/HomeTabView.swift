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
    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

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
                VStack(alignment: .leading, spacing: 22) {
                    // Always first, as Apple Music pins Favorite Songs at the top.
                    if !isEmpty {
                        pinnedSection
                    }

                    if !topPicks.isEmpty {
                        HomeTopPicksShelf(
                            items: topPicks,
                            zoomNamespace: zoomNamespace
                        )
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
                        HomePlaylistsShelfHost(
                            playlists: homePlaylists,
                            zoomNamespace: zoomNamespace
                        )
                    }
                }
                .padding(.vertical, 8)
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
            }
            .sheet(isPresented: $showingAddMusic) { AddMusicSheet() }
            .onAppear(perform: scheduleLoad)
            .onChange(of: libraryManager.libraryRevision) { _, _ in
                scheduleLoad()
            }
            .onChange(of: libraryManager.entitiesLoaded) { _, _ in
                scheduleLoad()
            }
            .onDisappear {
                loadTask?.cancel()
            }
        }
    }

    private var isEmpty: Bool {
        libraryManager.countsLoaded && libraryManager.totalTrackCount == 0
    }

    // MARK: - Pinned Section (Favorites always #1)

    @ViewBuilder
    private var pinnedSection: some View {
        let userPins = resolvedUserPins
        if userPins.isEmpty {
            favoritesSoloTile
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: String(localized: "Pinned"))

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    alignment: .leading,
                    spacing: 16
                ) {
                    if let favorites = smartPlaylist(DefaultPlaylists.favorites) {
                        favoritesGridTile(favorites)
                    }
                    ForEach(userPins) { item in
                        userPinnedTile(item)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Music's Favorite Songs tile when nothing else is pinned yet: centered
    /// square with a soft shadow and name underneath, split into separate
    /// accessibility links so the contrast audit measures black text on white.
    @ViewBuilder
    private var favoritesSoloTile: some View {
        if let favorites = smartPlaylist(DefaultPlaylists.favorites) {
            VStack(spacing: 8) {
                NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                    PlaylistCoverView(cover: .appleFavorites, cornerRadius: Self.favoritesCornerRadius)
                        .frame(width: Self.favoritesTileSide, height: Self.favoritesTileSide)
                        .detailZoomSource(
                            .playlist(favorites.id),
                            in: zoomNamespace,
                            cornerRadius: Self.favoritesCornerRadius
                        )
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)

                NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                    Text(DefaultPlaylists.displayName(for: favorites))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: Self.favoritesTileSide, minHeight: 44, alignment: .top)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(TrackCountText.songs(favorites.trackCount))
                .accessibilityIdentifier("home.favorites")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
        }
    }

    private var pinLineLimit: Int? {
        dynamicTypeSize.isAccessibilitySize ? nil : 2
    }

    private func favoritesGridTile(_ favorites: Playlist) -> some View {
        VStack(spacing: 6) {
            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                PlaylistCoverView(cover: .appleFavorites, cornerRadius: Self.favoritesCornerRadius)
                    .aspectRatio(1, contentMode: .fit)
                    .detailZoomSource(
                        .playlist(favorites.id),
                        in: zoomNamespace,
                        cornerRadius: Self.favoritesCornerRadius
                    )
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityHidden(true)

            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                Text(DefaultPlaylists.displayName(for: favorites))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(pinLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(TrackCountText.songs(favorites.trackCount))
            .accessibilityIdentifier("home.favorites")
        }
    }

    private enum ResolvedPin: Identifiable {
        case playlist(Playlist)
        case album(AlbumEntity)
        case artist(ArtistEntity)

        var id: String { pin.id }

        var pin: HomePin {
            switch self {
            case .playlist(let playlist): .playlist(playlist.id)
            case .album(let album): .album(album.albumId ?? 0)
            case .artist(let artist): .artist(artist.name)
            }
        }
    }

    private var resolvedUserPins: [ResolvedPin] {
        guard !pinStore.items.isEmpty else { return [] }
        let playlistsByID = Dictionary(uniqueKeysWithValues: playlistMetadata.playlists.map { ($0.id, $0) })
        let albumsByID = Dictionary(
            libraryManager.albumEntities.compactMap { album in album.albumId.map { ($0, album) } },
            uniquingKeysWith: { first, _ in first }
        )
        let artistsByName = Dictionary(uniqueKeysWithValues: libraryManager.artistEntities.map { ($0.name, $0) })

        return pinStore.items.compactMap { pin in
            switch pin {
            case .playlist(let id):
                guard let playlist = playlistsByID[id], playlist.name != DefaultPlaylists.favorites else { return nil }
                return .playlist(playlist)
            case .album(let id):
                guard let album = albumsByID[id] else { return nil }
                return .album(album)
            case .artist(let name):
                guard let artist = artistsByName[name] else { return nil }
                return .artist(artist)
            }
        }
    }

    @ViewBuilder
    private func userPinnedTile(_ item: ResolvedPin) -> some View {
        switch item {
        case .playlist(let playlist):
            VStack(spacing: 6) {
                NavigationLink(value: LibraryDestination.playlist(playlist.id)) {
                    PlaylistArtworkView(
                        playlist: playlist,
                        tracks: LibraryScreenCache.shared.playlistPreviews[playlist.id] ?? playlist.tracks,
                        cornerRadius: 10,
                        iconSize: 24
                    )
                    .aspectRatio(1, contentMode: .fit)
                    .detailZoomSource(.playlist(playlist.id), in: zoomNamespace, cornerRadius: 10)
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)

                NavigationLink(value: LibraryDestination.playlist(playlist.id)) {
                    Text(PlaylistDisplay.name(for: playlist))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                }
                .buttonStyle(.plain)
            }
            .contextMenu { unpinMenu(item.pin) }

        case .album(let album):
            VStack(spacing: 6) {
                NavigationLink(value: LibraryDestination.album(album)) {
                    ArtworkTile(
                        data: album.displayArtwork,
                        cacheKey: album.albumId.map(ArtworkCacheKey.album),
                        cornerRadius: 10,
                        iconSize: 24,
                        maxPixelSize: RecentAlbumsShelf.artworkPixelSize
                    )
                    .aspectRatio(1, contentMode: .fit)
                    .detailZoomSource(.album(album.id), in: zoomNamespace, cornerRadius: 10)
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)

                NavigationLink(value: LibraryDestination.album(album)) {
                    Text(album.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                }
                .buttonStyle(.plain)
            }
            .contextMenu { unpinMenu(item.pin) }

        case .artist(let artist):
            VStack(spacing: 6) {
                NavigationLink(value: LibraryDestination.artist(name: artist.name)) {
                    Group {
                        if let data = artist.displayArtwork {
                            ArtworkTile(
                                data: data,
                                cacheKey: ArtworkCacheKey.artist(artist.name),
                                cornerRadius: 60,
                                iconSize: 24,
                                maxPixelSize: 240
                            )
                            .clipShape(Circle())
                        } else {
                            ZStack {
                                Circle().fill(Color.secondary.opacity(0.14))
                                Text(artist.name.artistInitials)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)

                NavigationLink(value: LibraryDestination.artist(name: artist.name)) {
                    Text(artist.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                }
                .buttonStyle(.plain)
            }
            .contextMenu { unpinMenu(item.pin) }
        }
    }

    private func unpinMenu(_ pin: HomePin) -> some View {
        Button(role: .destructive) {
            pinStore.remove(pin)
        } label: {
            Label(String(localized: "Unpin from Home"), systemImage: "pin.slash")
        }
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
                zoomID: nil,
                onPlay: { playlistManager.playLibrary(tracks) }
            ))
        }

        if let topHeavy = homeFeed?.heavyRotation.first ?? recentAlbums.first {
            picks.append(HomeTopPickItem(
                id: "pick.heavy.\(topHeavy.id)",
                eyebrow: String(localized: "Heavy Rotation"),
                title: topHeavy.displayName,
                subtitle: topHeavy.artistName ?? TrackCountText.songs(topHeavy.trackCount),
                artwork: .album(topHeavy),
                destination: .album(topHeavy),
                zoomID: .album(topHeavy.id),
                onPlay: { playAlbum(topHeavy) }
            ))
        }

        if let rediscover = homeFeed?.rediscover.first {
            picks.append(HomeTopPickItem(
                id: "pick.rediscover.\(rediscover.id)",
                eyebrow: String(localized: "Rediscover"),
                title: rediscover.displayName,
                subtitle: rediscover.artistName ?? TrackCountText.songs(rediscover.trackCount),
                artwork: .album(rediscover),
                destination: .album(rediscover),
                zoomID: .album(rediscover.id),
                onPlay: { playAlbum(rediscover) }
            ))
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

    private static let favoritesTileSide: CGFloat = 132
    private static let favoritesCornerRadius: CGFloat = 12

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

/// Isolates `LibraryScreenCache.playlistPreviews` observation to the bottom
/// playlists shelf so preview/track-revision updates do not redraw all of Home.
private struct HomePlaylistsShelfHost: View {
    let playlists: [Playlist]
    let zoomNamespace: Namespace.ID
    @ObservedObject private var screenCache = LibraryScreenCache.shared

    var body: some View {
        HomePlaylistsShelf(
            playlists: playlists,
            previews: screenCache.playlistPreviews,
            zoomNamespace: zoomNamespace
        )
    }
}

// MARK: - Create Playlist Sheet (iOS)

struct CreatePlaylistSheet: View {
    @EnvironmentObject var playlistManager: PlaylistManager
    @Binding var isPresented: Bool
    @Binding var playlistName: String
    let tracksToAdd: [Track]
    let onCreate: () -> Void
    /// The sheet exists to take a name: the keyboard is up on arrival, as in
    /// Music, instead of asking for a tap on the only field.
    @FocusState private var isNameFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField(String(localized: "Playlist Name"), text: $playlistName)
                    .focused($isNameFocused)
                    .onAppear { isNameFocused = true }
                    .onSubmit {
                        if !playlistName.isEmpty {
                            onCreate()
                        }
                    }

                if !tracksToAdd.isEmpty {
                    Section {
                        Text(String(localized: "Will add: \(tracksToAdd.count) tracks"))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(String(localized: "New Playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        playlistName = ""
                        isPresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Create")) {
                        onCreate()
                    }
                    .disabled(playlistName.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
