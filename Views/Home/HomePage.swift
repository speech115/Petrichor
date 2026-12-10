import SwiftUI

/// Home, laid out as the Music app's: shelves of recently played albums,
/// the playlists and the library's most played artists. Albums and artists
/// open their pages, playlists open in the Playlists section.
struct HomePage: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    let onOpenEntity: (any Entity) -> Void
    let onOpenPlaylist: (Playlist) -> Void

    /// Artists on the shelf: the library's largest, a stand-in for "your
    /// artists" that needs no play history.
    private static let artistLimit = 15

    /// The Music app's Home tile and gap.
    static let tileSize: CGFloat = 180
    private static let artistTileSize: CGFloat = 112
    /// The page's side margin, kept inside the shelves' scrolls.
    private static let margin: CGFloat = 34

    /// The last shelves, so Home shows them at once while fresh ones load.
    @MainActor private static var lastRecentAlbums: [AlbumEntity] = []
    @MainActor private static var lastTopArtists: [ArtistEntity] = []
    @MainActor private static var lastTopArtistsRevision: Int = -1
    @State private var recentAlbums: [AlbumEntity] = HomePage.lastRecentAlbums
    @State private var topArtists: [ArtistEntity] = HomePage.lastTopArtists

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Home")
                    .font(.system(size: 34, weight: .bold))
                    .padding(.horizontal, Self.margin)

                if !recentAlbums.isEmpty {
                    recentShelf
                }

                if !shelfPlaylists.isEmpty {
                    EntityShelf(title: String(localized: "Playlists"), horizontalInset: Self.margin) {
                        ForEach(shelfPlaylists) { playlist in
                            PlaylistTile(
                                playlist: playlist,
                                onPlay: { playPlaylist(playlist) },
                                onOpen: { onOpenPlaylist(playlist) }
                            )
                        }
                    }
                }

                if !topArtists.isEmpty {
                    EntityShelf(title: LibraryFilterType.artists.pluralDisplayName, horizontalInset: Self.margin) {
                        ForEach(topArtists) { artist in
                            EntityTile(entity: artist, subtitle: String(localized: "\(artist.trackCount) songs"), size: Self.artistTileSize) {
                                onOpenEntity(artist)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .softTopScrollEdgeEffect()
        // Reloaded whenever Home is shown: the shelf follows what was just played.
        .task(id: libraryManager.libraryRevision) {
            await loadRecentAlbums()
        }
        .task(id: libraryManager.entitiesRevision) {
            let revision = libraryManager.entitiesRevision
            if Self.lastTopArtistsRevision == revision, !Self.lastTopArtists.isEmpty {
                topArtists = Self.lastTopArtists
                return
            }
            let entities = libraryManager.artistEntities
            let computed = Array(entities.sorted { $0.trackCount > $1.trackCount }.prefix(Self.artistLimit))
            Self.lastTopArtists = computed
            Self.lastTopArtistsRevision = revision
            topArtists = computed
        }
    }

    // MARK: - Recently Played

    private var recentShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let recentlyPlayed = smartPlaylist(DefaultPlaylists.recentlyPlayed) {
                Button { onOpenPlaylist(recentlyPlayed) } label: {
                    HStack(spacing: 4) {
                        Text("Recently Played")
                        Image(systemName: Icons.chevronRight)
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Self.margin)
            } else {
                Text("Recently Played")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, Self.margin)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(recentAlbums) { album in
                        EntityTile(
                            entity: album,
                            subtitle: album.artistName,
                            size: Self.tileSize,
                            onPlay: { playAlbum(album) },
                            onOpen: { onOpenEntity(album) }
                        )
                    }
                }
            }
            .contentMargins(.horizontal, Self.margin, for: .scrollContent)
        }
    }

    private func playAlbum(_ album: AlbumEntity) {
        let tracks = libraryManager.getTracksForAlbum(album)
        guard let first = tracks.first else { return }
        playlistManager.playTrack(first, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }

    private func playPlaylist(_ playlist: Playlist) {
        Task {
            if playlist.tracks.isEmpty {
                if playlist.type == .smart {
                    await playlistManager.loadSmartPlaylistTracks(playlist)
                } else {
                    await playlistManager.loadPlaylistTracks(for: playlist.id)
                }
            }
            if let updated = playlistManager.playlists.first(where: { $0.id == playlist.id }),
               !updated.tracks.isEmpty {
                playlistManager.playTrackFromPlaylist(updated, at: 0)
            }
        }
    }

    // MARK: - Data

    /// Favorites first, then the user's and imported playlists in sidebar order.
    private var shelfPlaylists: [Playlist] {
        let favorites = smartPlaylist(DefaultPlaylists.favorites).map { [$0] } ?? []
        let others = playlistManager.playlists.filter { $0.type == .regular && !PlaylistSource.isHidden($0) }
        return favorites + others
    }

    private func smartPlaylist(_ name: String) -> Playlist? {
        playlistManager.playlists.first { $0.type == .smart && $0.name == name }
    }

    private func loadRecentAlbums() async {
        let library = libraryManager
        let counts = Dictionary(
            library.albumEntities.compactMap { album in album.albumId.map { ($0, album.trackCount) } }
        ) { first, _ in first }
        let albums = await Task.detached(priority: .userInitiated) {
            library.recentlyPlayedAlbums(trackCountsByAlbumID: counts)
        }.value
        guard !Task.isCancelled else { return }
        Self.lastRecentAlbums = albums
        // Same shelf: keep the tiles instead of rebuilding them.
        let shelf = { (albums: [AlbumEntity]) in albums.map { "\($0.albumId ?? 0)|\($0.name)|\($0.trackCount)" } }
        guard shelf(albums) != shelf(recentAlbums) else { return }
        recentAlbums = albums
    }
}

/// A playlist on the Home shelf: its cover (pinned cover, saved artwork or
/// the four-cover collage) with the name and song count under it.
private struct PlaylistTile: View {
    let playlist: Playlist
    var onPlay: (() -> Void)?
    let onOpen: () -> Void

    private static let size = HomePage.tileSize
    private static let pixelSize = Int(ceil(HomePage.tileSize * 2))
    @MainActor private static let decodedCache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var artwork: SidebarItemArtwork?
    @State private var decodedImage: PlatformImage?
    @State private var isHovered = false

    @MainActor
    init(playlist: Playlist, onPlay: (() -> Void)? = nil, onOpen: @escaping () -> Void) {
        self.playlist = playlist
        self.onPlay = onPlay
        self.onOpen = onOpen
        let resolved = PlaylistSidebarArtwork.resolve(for: playlist)
        _artwork = State(initialValue: resolved)
        if case .data(let data) = resolved {
            let key = "\(playlist.id.uuidString)-\(ArtworkCacheKey.data(data))" as NSString
            _decodedImage = State(initialValue: Self.decodedCache.object(forKey: key))
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // The whole tile, cover and caption, is one button, as the Music app's.
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                cover
                    .frame(width: Self.size, height: Self.size)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(PlaylistDisplay.name(for: playlist)).font(.system(size: 13, weight: .semibold))
                    Text(String(localized: "\(playlist.trackCount) songs"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(width: Self.size, alignment: .leading)
            }
            .frame(width: Self.size, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            if let onPlay, playlist.trackCount > 0, isHovered {
                Button(action: onPlay) {
                    Image(systemName: Icons.playFill)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain).interactiveGlassCircle().padding(8).help("Play")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                .frame(width: Self.size, height: Self.size, alignment: .bottomLeading)
            }
        }
        .onHover { hovering in withAnimation(.easeInOut(duration: 0.15)) { isHovered = hovering } }
        .task(id: playlist.id) { await loadCover() }
    }

    private func loadCover() async {
        var resolved = PlaylistSidebarArtwork.resolve(for: playlist)
        if resolved == nil {
            resolved = await PlaylistSidebarArtwork.resolveOrWarmCollage(
                for: playlist, database: libraryManager.databaseManager
            )
        }
        guard !Task.isCancelled else { return }
        artwork = resolved
        guard case .data(let data) = resolved else { decodedImage = nil; return }
        let key = "\(playlist.id.uuidString)-\(ArtworkCacheKey.data(data))" as NSString
        if let cached = Self.decodedCache.object(forKey: key) { decodedImage = cached; return }
        let pixelSize = Self.pixelSize
        let cgImage = await Task.detached(priority: .userInitiated) {
            ImageUtils.downsampleCGImage(from: data, maxPixelSize: pixelSize)
        }.value
        guard !Task.isCancelled else { return }
        let decoded = cgImage.map { PlatformImage.from(cgImage: $0) }
        if let decoded, let cgImage {
            Self.decodedCache.setObject(decoded, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
        }
        decodedImage = decoded
    }

    @ViewBuilder private var cover: some View {
        switch artwork {
        case .data:
            if let decodedImage {
                Image(platformImage: decodedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        case .playlistCover(let cover):
            PlaylistCoverView(cover: cover, cornerRadius: 10)
                // The Music app keeps the cover tiles light in Dark Mode too.
                .environment(\.colorScheme, .light)
        case nil:
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
        }
    }
}
