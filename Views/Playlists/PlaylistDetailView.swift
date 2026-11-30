import SwiftUI

struct PlaylistDetailView: View {
    let playlistID: UUID

    @EnvironmentObject var playlistManager: PlaylistManager
    @State private var selectedTrackID: String?
    @State private var gradientColors: [Color] = []
    @State private var gradientRevision: UInt64 = 0
    @State private var artworkData: Data?
    /// The toolbar's "Find in Playlist" text.
    @State private var searchText = ""

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true

    @AppStorage("trackTableRowSize")
    private var trackTableRowSize: TableRowSize = .expanded

    @Environment(\.colorScheme)
    var colorScheme

    @State private var playlistSortOrder = [TrackSortField.dateAdded.getComparator(ascending: true)]

    // Convenience initializer for when you have a Playlist object
    init(playlist: Playlist) {
        self.playlistID = playlist.id
    }

    // Standard initializer with playlist ID
    init(playlistID: UUID) {
        self.playlistID = playlistID
    }

    // Get the current playlist from the manager
    private var playlist: Playlist? {
        playlistManager.playlists.first { $0.id == playlistID }
    }

    var body: some View {
        if let playlist = playlist {
            GeometryReader { geometry in
                if let list = trackList(of: playlist, topSafeArea: geometry.safeAreaInsets.top) {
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
            .artworkWash(gradientColors)
            .toolbar { playlistToolbar }
            .task(id: playlistArtworkTaskID) {
                let fresh = await playlist.warmArtworkCacheIfNeeded()
                // nil with empty tracks means "not loaded yet", not "no artwork"
                if fresh == nil && playlist.tracks.isEmpty { return }
                artworkData = fresh
                updateGradientColors()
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
            .onChange(of: colorScheme) {
                updateGradientColors()
            }
            .onChange(of: useArtworkColors) {
                updateGradientColors()
            }
        } else {
            playlistNotFoundView
        }
    }

    // MARK: - Playlist Header

    /// As in the Music app: the title level with the cover's middle, the
    /// actions on its bottom edge.
    @ViewBuilder private var playlistHeader: some View {
        if playlist != nil {
            PlaylistHeader {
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

    // MARK: - Toolbar

    /// The Music app's playlist toolbar: "…" and the list options share one
    /// glass group, then "Find in Playlist". The window's toolbar puts a
    /// flexible space before them, so they sit together at the right.
    @ToolbarContentBuilder private var playlistToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Menu {
                Button("Play", systemImage: Icons.playFill) { playPlaylist() }
                Button("Shuffle", systemImage: Icons.shuffleFill) { playPlaylist(shuffle: true) }
                if playlist?.isUserEditable == true {
                    Divider()
                    Button("Edit", systemImage: Icons.edit) {
                        if playlist?.type == .smart { editSmartPlaylistRules() } else { editRegularPlaylist() }
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("More")

            TrackTableOptionsDropdown(
                sortOrder: $playlistSortOrder,
                tableRowSize: $trackTableRowSize,
                playlistID: playlistID,
                showCustomSort: playlist?.type == .regular,
                isToolbarItem: true
            )
            .id(playlistID)
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }
        ToolbarItem(placement: .automatic) {
            PlaylistSearchField(text: $searchText)
        }
    }

    // MARK: - Playlist Content

    /// The tracks "Find in Playlist" leaves: title, artist or album containing
    /// the text, ignoring case and diacritics.
    private func visibleTracks(of playlist: Playlist) -> [Track] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return playlist.tracks }
        return playlist.tracks.filter {
            $0.title.localizedStandardContains(query)
                || $0.displayArtist.localizedStandardContains(query)
                || $0.displayAlbum.localizedStandardContains(query)
        }
    }

    private var playlistContent: some View {
        Group {
            if let playlist, !playlist.tracks.isEmpty, visibleTracks(of: playlist).isEmpty {
                // The table keeps its rows when handed none, so an empty search gets its own view.
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyPlaylistView
            }
        }
    }

    /// The songs with the page header scrolling above them, or nil when there
    /// are none to show (empty playlist, nothing found).
    private func trackList(of playlist: Playlist, topSafeArea: CGFloat) -> TrackView? {
        let tracks = visibleTracks(of: playlist)
        guard !tracks.isEmpty else { return nil }
        return TrackView(
            tracks: tracks,
            selectedTrackID: $selectedTrackID,
            playlistID: playlistID,
            entityID: nil,
            sortOrder: $playlistSortOrder,
            onPlayTrack: { track in
                if let index = playlist.tracks.firstIndex(of: track) {
                    playlistManager.playTrackFromPlaylist(playlist, at: index)
                    selectedTrackID = track.id
                }
            },
            contextMenuItems: { track, _ in
                TrackContextMenu.createMenuItems(
                    for: track,
                    playlistManager: playlistManager,
                    currentContext: .playlist(playlist)
                )
            },
            pageHeader: AnyView(playlistHeader),
            topSafeArea: topSafeArea
        )
    }

    // MARK: - Empty Playlist View

    @ViewBuilder private var emptyPlaylistView: some View {
        if let playlist = playlist {
            VStack(spacing: 20) {
                if let cover = PlaylistCover.of(playlist) {
                    PlaylistCoverView(cover: cover, cornerRadius: 12)
                        // The Music app keeps the cover tiles light in Dark Mode too.
                        .environment(\.colorScheme, .light)
                        .frame(width: 80, height: 80)
                } else {
                    SymbolImage(playlistIcon)
                        .font(.system(size: 60))
                        .foregroundColor(.gray)
                }

                Text(emptyStateTitle)
                    .font(.headline)

                Text(emptyStateMessage)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                if playlist.type == .regular {
                    Button("Edit") {
                        editRegularPlaylist()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }

    // MARK: - Playlist Not Found View

    private var playlistNotFoundView: some View {
        VStack {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 48))
                .foregroundColor(.gray)

            Text("Playlist not found")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helper Properties

    private var playlistIcon: String {
        guard let playlist = playlist else { return Icons.musicNoteList }

        return Icons.defaultPlaylistIcon(for: playlist)
    }

    private var emptyStateTitle: String {
        guard let playlist = playlist else { return String(localized: "Empty Playlist") }

        return DefaultPlaylists.noSongsText(for: playlist)
    }

    private var emptyStateMessage: String {
        guard let playlist = playlist else { return "" }

        return DefaultPlaylists.emptyStateText(for: playlist)
    }

    // MARK: - Action Methods

    /// Swaps in the selected playlist's cover/cached collage synchronously, so
    /// the reused view never flashes the previous playlist's artwork.
    private func seedArtworkFromCache() {
        artworkData = playlist?.artworkData
        updateGradientColors()
    }

    private func updateGradientColors() {
        gradientRevision &+= 1
        let revision = gradientRevision
        guard useArtworkColors,
              let playlist = playlist,
              let artworkData = artworkData else {
            gradientColors = []
            return
        }
        let playlistID = playlist.id
        let isDark = colorScheme == .dark
        Task { @MainActor in
            let resolved = await ImageUtils.cachedBackgroundGradientColors(
                id: playlistID.uuidString,
                imageData: artworkData,
                isDark: isDark
            )
            guard !Task.isCancelled,
                  gradientRevision == revision,
                  self.playlist?.id == playlistID,
                  useArtworkColors,
                  self.artworkData == artworkData,
                  (colorScheme == .dark) == isDark else { return }
            gradientColors = resolved
        }
    }

    private var playlistArtworkTaskID: String {
        // Order-independent signature of the cover-feeding tracks, so the collage + gradient
        // only recompute when the cover content actually changes, not on reorder or other
        // unrelated edits (dateModified/track count).
        playlist?.artworkSignature ?? "nil"
    }

    private func loadSortPreference() {
        let sortManager = PlaylistSortManager.shared

        // Built-in smart playlists (Favorites) always open in their own order,
        // the one the iPhone shows; a header click re-sorts only until reopened.
        let isBuiltIn = playlist?.type == .smart && playlist?.isUserEditable == false
        if !isBuiltIn, sortManager.hasSortPreference(for: playlistID) {
            let field = sortManager.getSortField(for: playlistID)
            if field == .custom {
                NotificationCenter.default.post(
                    name: .trackTableSortChanged,
                    object: nil,
                    userInfo: ["isCustomSort": true]
                )
            } else {
                let ascending = sortManager.getSortAscending(for: playlistID)
                playlistSortOrder = [field.getComparator(ascending: ascending)]
            }
            return
        }

        // No stored preference: use smart playlist default or dateAdded
        if let criteria = playlist?.smartCriteria,
           let sortBy = criteria.sortBy {
            let fieldMap: [String: TrackSortField] = [
                "dateAdded": .dateAdded,
                "dateFavorited": .dateFavorited,
                "title": .title,
                "artist": .artist,
                "album": .album,
                "genre": .genre,
                "year": .year,
                "duration": .duration,
                "playCount": .playCount,
                "lastPlayedDate": .lastPlayedDate,
                "trackNumber": .trackNumber,
                "discNumber": .discNumber,
                "filename": .filename,
            ]
            if let field = fieldMap[sortBy] {
                playlistSortOrder = [field.getComparator(ascending: criteria.sortAscending)]
            } else {
                // Smart criteria sort (e.g. playCount, lastPlayedDate) has no table column,
                // so tracks arrive pre-sorted from DB and we preserve that order.
                NotificationCenter.default.post(
                    name: .trackTableSortChanged,
                    object: nil,
                    userInfo: ["isCustomSort": true]
                )
            }
        } else {
            playlistSortOrder = [TrackSortField.dateAdded.getComparator(ascending: true)]
        }
    }

    private func loadPlaylistTracksIfNeeded() {
        guard let playlist = playlist else { return }

        if playlist.type == .smart && playlist.tracks.isEmpty {
            // Load smart playlist tracks using the optimized query
            Task {
                await playlistManager.loadSmartPlaylistTracks(playlist)
            }
        } else if playlist.type == .regular && playlist.tracks.isEmpty {
            // Load regular playlist tracks
            Task {
                await playlistManager.loadPlaylistTracks(for: playlist.id)
            }
        }
    }

    private func playPlaylist(shuffle: Bool = false) {
        guard let playlist = playlist, !playlist.tracks.isEmpty else { return }

        NotificationCenter.default.post(
            name: .playPlaylistTracks,
            object: nil,
            userInfo: ["playlistID": playlist.id, "shuffle": shuffle]
        )
    }

    private func editSmartPlaylistRules() {
        guard let playlist = playlist else { return }
        playlistManager.showEditSmartPlaylistModal(playlist)
    }

    private func editRegularPlaylist() {
        guard let playlist = playlist else { return }
        playlistManager.showEditRegularPlaylistModal(playlist)
    }
}

// MARK: - Preview

#Preview("Regular Playlist") {
    let samplePlaylist = Playlist(name: "My Favorite Songs", tracks: [])

    return PlaylistDetailView(playlist: samplePlaylist)
        .environmentObject({
            let manager = PlaylistManager()
            manager.playlists = [samplePlaylist]
            return manager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playbackManager
        }())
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

    return PlaylistDetailView(playlist: smartPlaylist)
        .environmentObject({
            let manager = PlaylistManager()
            manager.playlists = [smartPlaylist]
            return manager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playbackManager
        }())
        .frame(height: 600)
}

/// "Find in Playlist": a magnifying glass and a plain field, drawn by the
/// toolbar's own glass capsule, as the Music app's.
private struct PlaylistSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find in Playlist", text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 300)
    }
}
