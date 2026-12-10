import SwiftUI

struct PlaylistDetailView: View {
    let playlistID: UUID
    let playlistManager: PlaylistManager
    @StateObject private var playlistObservation: SinglePlaylistObservation
    @State var selectedTrackID: String?
    @State var artworkData: Data?
    /// The toolbar's "Find in Playlist" text.
    @State var searchText = ""

    @AppStorage("trackTableRowSize")
    var trackTableRowSize: TableRowSize = .expanded

    @State var playlistSortOrder = [TrackSortField.dateAdded.getComparator(ascending: true)]

    // Convenience initializer for when you have a Playlist object
    init(playlist: Playlist, playlistManager: PlaylistManager) {
        self.init(playlistID: playlist.id, playlistManager: playlistManager)
    }

    // Standard initializer with playlist ID
    init(playlistID: UUID, playlistManager: PlaylistManager) {
        self.playlistID = playlistID
        self.playlistManager = playlistManager
        _playlistObservation = StateObject(
            wrappedValue: SinglePlaylistObservation(playlistID: playlistID, manager: playlistManager)
        )
    }

    // Get the current playlist from the narrow observation
    var playlist: Playlist? {
        playlistObservation.playlist
    }

    var body: some View {
        if let playlist = playlist {
            Group {
                if let list = trackList(of: playlist) {
                    // The whole page scrolls with the songs, as in the Music
                    // app: the list runs up under the toolbar, and the header
                    // rides inside it (see `TrackTableContainer`).
                    list.ignoresSafeArea(.container, edges: .top)
                } else {
                    VStack(spacing: 0) {
                        playlistHeader
                        playlistContent
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .toolbar { playlistToolbar }
            .task(id: playlistArtworkTaskID) {
                let fresh = await playlist.warmArtworkCacheIfNeeded()
                // nil with empty tracks means "not loaded yet", not "no artwork"
                if fresh == nil && playlist.tracks.isEmpty { return }
                artworkData = fresh
            }
            .onChange(of: playlistID) {
                // Fired when this view is reused for a different playlist.
                selectedTrackID = nil
                searchText = ""
                seedArtworkFromCache()
                loadPlaylistTracksIfNeeded()
                loadSortPreference()
            }
            .onChange(of: playlist.dateModified) {
                // Fired after an edit (e.g. smart-playlist rules changed) that cleared tracks.
                loadPlaylistTracksIfNeeded()
            }
            .onAppear {
                if artworkData == nil {
                    seedArtworkFromCache()
                }
                loadPlaylistTracksIfNeeded()
                loadSortPreference()
            }
        } else {
            playlistNotFoundView
        }
    }

    // MARK: - Playlist Header

    /// As in the Music app: the title level with the cover's middle, the
    /// actions on its bottom edge.
    @ViewBuilder var playlistHeader: some View {
        if playlist != nil {
            PlaylistHeader(insets: DetailPageStyle.coverHeaderInsets) {
                HStack(alignment: .bottom, spacing: 32) {
                    playlistArtwork

                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        playlistInfo
                        Spacer(minLength: 16)
                        playlistControls
                    }
                    .frame(height: DetailPageStyle.artworkSize)

                    Spacer()
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A playlist's own cover (Favorites' star, a service's artwork) wins
    /// over the collage sampled from its tracks.
    private var playlistArtwork: some View {
        Group {
            if let playlist, let cover = PlaylistCover.of(playlist) {
                PlaylistCoverView(cover: cover, cornerRadius: 0)
                    // The Music app keeps the cover tiles light in Dark Mode too.
                    .environment(\.colorScheme, .light)
            } else if let artworkData,
                      let platformImage = PlatformImage(data: artworkData) {
                Image(platformImage: platformImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
                    .overlay(
                        SymbolImage(playlistIcon)
                            .font(.system(size: 64))
                            .foregroundColor(.secondary)
                    )
            }
        }
        .detailArtworkFrame()
    }

    private var playlistInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                Text(playlist.map(PlaylistDisplay.name) ?? "")
                    .font(DetailPageStyle.titleFont)
                    .lineLimit(2)

                // The Music app marks its Favorite Songs list with a small star
                // centered on the title line.
                if isFavorites {
                    // Measured off the Music app against the title's ink: the
                    // star is 0.6 of its height, as far after it, and sits a
                    // little below its middle.
                    Image(systemName: Icons.starFill)
                        .font(.system(size: 12))
                        .offset(y: 3)
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                }
            }

            if let playlist = playlist {
                HStack {
                    Text(String(localized: "\(playlist.trackCount) songs"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    if playlist.trackCount > 0 {
                        Text("•")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Text(playlist.formattedTotalDuration)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private var isFavorites: Bool {
        playlist.map { PlaylistCover.of($0) == .appleFavorites } ?? false
    }

    private var playlistControls: some View {
        PlayShuffleButtons(
            onPlay: { playPlaylist() },
            onShuffle: { playPlaylist(shuffle: true) },
            isDisabled: playlist?.trackCount == 0,
            // swiftlint:disable:next trailing_closure
            extra: {
                if playlist?.type == .regular {
                    Button(action: editRegularPlaylist) {
                        Label("Edit", systemImage: Icons.edit)
                    }
                    .help("Edit")
                } else if playlist?.type == .smart && playlist?.isUserEditable == true {
                    Button(action: editSmartPlaylistRules) {
                        Label("Edit", systemImage: Icons.edit)
                    }
                    .help("Edit")
                }
            }
        )
    }
}

// MARK: - Preview

#Preview("Regular Playlist") {
    let samplePlaylist = Playlist(name: "My Favorite Songs", tracks: [])
    let manager = PlaylistManager()
    manager.playlists = [samplePlaylist]

    return PlaylistDetailView(playlist: samplePlaylist, playlistManager: manager)
        .environmentObject(manager)
        .environmentObject(AppCoordinator().playbackManager)
        .frame(height: 600)
}

#Preview("Smart Playlist") {
    let smartPlaylist = Playlist(
        name: DefaultPlaylists.favorites,
        criteria: SmartPlaylistCriteria(
            rules: [
                SmartPlaylistCriteria.Rule(
                    field: "isFavorite",
                    condition: .equals,
                    value: "true"
                )
            ],
            sortBy: "title",
            sortAscending: true
        ),
        isUserEditable: false
    )
    let manager = PlaylistManager()
    manager.playlists = [smartPlaylist]

    return PlaylistDetailView(playlist: smartPlaylist, playlistManager: manager)
        .environmentObject(manager)
        .environmentObject(AppCoordinator().playbackManager)
        .frame(height: 600)
}
