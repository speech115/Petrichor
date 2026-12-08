import SwiftUI

extension PlaylistDetailView {
    // MARK: - Toolbar

    /// The Music app's playlist toolbar: "…" and the list options share one
    /// glass group, followed by the native `.searchable` toolbar field.
    @ToolbarContentBuilder var playlistToolbar: some ToolbarContent {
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
                    // Medium, as the Music app's toolbar glyphs.
                    .fontWeight(.medium)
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
        ToolbarSpacer(.fixed)
        // Native AppKit NSSearchField in the detail toolbar so it stays left of the inspector divider.
        ToolbarItem(placement: .automatic) {
            SearchInputField(
                text: $searchText,
                placeholder: String(localized: "Find in Playlist"),
                fontSize: 13,
                controlSize: .large
            )
            .frame(width: 327)
        }
    }

    // MARK: - Playlist Content

    /// The tracks "Find in Playlist" leaves, using the shared multi-word matcher.
    func visibleTracks(of playlist: Playlist) -> [Track] {
        PlaylistFind.filter(playlist.tracks, query: searchText)
    }

    var playlistContent: some View {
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
    func trackList(of playlist: Playlist) -> TrackView? {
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
            pageHeader: AnyView(playlistHeader)
        )
    }

    // MARK: - Empty / Not Found Views

    @ViewBuilder var emptyPlaylistView: some View {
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

    var playlistNotFoundView: some View {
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

    var playlistIcon: String {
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
    func seedArtworkFromCache() {
        artworkData = playlist?.artworkData
    }

    var playlistArtworkTaskID: String {
        // Order-independent signature of the cover-feeding tracks, so the collage + gradient
        // only recompute when the cover content actually changes, not on reorder or other
        // unrelated edits (dateModified/track count).
        playlist?.artworkSignature ?? "nil"
    }

    private static let smartSortFieldMap: [String: TrackSortField] = [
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

    func loadSortPreference() {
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

        applySmartOrDefaultSort()
    }

    private func applySmartOrDefaultSort() {
        guard let criteria = playlist?.smartCriteria,
              let sortBy = criteria.sortBy else {
            playlistSortOrder = [TrackSortField.dateAdded.getComparator(ascending: true)]
            return
        }

        if let field = Self.smartSortFieldMap[sortBy] {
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
    }

    func loadPlaylistTracksIfNeeded() {
        guard let playlist = playlist else { return }

        if playlist.type == .smart && playlist.tracks.isEmpty {
            Task {
                await playlistManager.loadSmartPlaylistTracks(playlist)
            }
        } else if playlist.type == .regular && playlist.tracks.isEmpty {
            Task {
                await playlistManager.loadPlaylistTracks(for: playlist.id)
            }
        }
    }

    func playPlaylist(shuffle: Bool = false) {
        guard let playlist = playlist, !playlist.tracks.isEmpty else { return }

        NotificationCenter.default.post(
            name: .playPlaylistTracks,
            object: nil,
            userInfo: ["playlistID": playlist.id, "shuffle": shuffle]
        )
    }

    func editSmartPlaylistRules() {
        guard let playlist = playlist else { return }
        playlistManager.showEditSmartPlaylistModal(playlist)
    }

    func editRegularPlaylist() {
        guard let playlist = playlist else { return }
        playlistManager.showEditRegularPlaylistModal(playlist)
    }
}
