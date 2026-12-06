//
// PlaylistDetailScreen (iOS)
//
// Detail screen for a playlist: the tracks in their stored order, exactly as
// `PlaylistManager` loaded them — no re-sorting in the view. Tracks whose
// file has vanished from disk stay in place, dimmed as missing, so they
// never shift their neighbours; a returned file revives the row on the next
// visit. Regular playlists load lazily on open; smart playlists re-evaluate
// through the manager and are refreshed by it on library changes.
//
// Rows reuse the shared TrackRow; gestures land on it in ticket 05.
//

import SwiftUI

struct PlaylistDetailScreen: View {
    let playlistID: UUID
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    @StateObject private var playlistObservation: SinglePlaylistObservation

    @EnvironmentObject private var libraryManager: LibraryManager
    @Environment(\.dismiss) private var dismiss

    @State private var showingAddSongs = false
    @State private var missingPaths: Set<String> = []
    @State private var showingRenameAlert = false
    @State private var renameText = ""
    @State private var showingDeleteConfirmation = false
    @State private var headerTint: Color?
    @State private var heroScroll = FavoritesHeroScroll()
    @State private var headerScrolledAway = false
    /// Apple Music's Edit: handles for reordering and delete circles. Drag
    /// reorder and swipe delete also work outside it.
    @State private var editMode = EditMode.inactive
    /// Music's search in a playlist, pulled down from under the bar.
    @State private var findText = ""

    private static let headerScrollAway: CGFloat = 380

    init(
        playlistID: UUID,
        playlistManager: PlaylistManager,
        playbackManager: PlaybackManager
    ) {
        self.playlistID = playlistID
        self.playlistManager = playlistManager
        self.playbackManager = playbackManager
        _playlistObservation = StateObject(
            wrappedValue: SinglePlaylistObservation(playlistID: playlistID, manager: playlistManager)
        )
    }

    private var isFinding: Bool {
        !findText.allSatisfy(\.isWhitespace)
    }

    private var playlist: Playlist? {
        playlistObservation.playlist
    }

    var body: some View {
        Group {
            if let playlist {
                let favorites = isFavorites(playlist)
                let editable = canEditContent(playlist)
                TrackListScreen(
                    identity: AnyHashable(tracksTaskID(playlist)),
                    load: { await loadTracks(playlist) },
                    sectioner: { [IndexedSection(key: "", items: $0)] },
                    initialRows: rows(playlist),
                    usesPlainStyle: true,
                    showEmptyState: false,
                    // Offsets in a found subset are not playlist positions.
                    onMove: editable && !isFinding ? { offsets, destination in
                        move(offsets, to: destination, in: playlist)
                    } : nil,
                    onDelete: editable && !isFinding ? { offsets in
                        remove(offsets, from: playlist)
                    } : nil,
                    header: { tracks in
                        VStack(spacing: 16) {
                            // Play and Shuffle stay on the whole playlist.
                            header(playlist, isFavorites: favorites, tracks: isFinding ? playlist.tracks : tracks)
                            if isFinding, tracks.isEmpty {
                                ContentUnavailableView.search(text: findText)
                            } else if tracks.isEmpty {
                                ContentUnavailableView {
                                    Label(DefaultPlaylists.noSongsText(for: playlist), systemImage: Icons.musicNoteList)
                                } description: {
                                    Text(playlist.type == .regular
                                         ? String(localized: "Choose songs from your library to start this playlist.")
                                         : String(localized: "Songs will appear here as you listen or add favorites."))
                                } actions: {
                                    if playlist.type == .regular && playlist.isContentEditable {
                                        Button("Add Songs") { showingAddSongs = true }.buttonStyle(.borderedProminent)
                                    }
                                }
                            }
                        }
                            .frame(maxWidth: .infinity)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    },
                    row: { track, _ in playlistTrackRow(track, playlist: playlist, isFavorites: favorites) }
                )
                .modifier(PlaylistSurfaceModifier(
                    isFavorites: favorites,
                    tint: headerTint,
                    scroll: heroScroll
                ))
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, offset in
                    if favorites {
                        heroScroll.offset = offset
                    }
                    let isAway = offset > Self.headerScrollAway
                    if isAway != headerScrolledAway {
                        withAnimation(.snappy) { headerScrolledAway = isAway }
                    }
                }
                .searchable(
                    text: $findText,
                    placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: String(localized: "Search")
                )
                .environment(\.editMode, $editMode)
            } else {
                ContentUnavailableView(
                    String(localized: "Playlist Not Found"),
                    systemImage: Icons.musicNoteList
                )
            }
        }
        .navigationTitle(playlist == nil ? String(localized: "Playlist Not Found") : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if headerScrolledAway, let playlist, !editMode.isEditing {
                ToolbarItem(placement: .principal) {
                    Button { playAll(playlist, tracks: playlist.tracks) } label: {
                        Label(PlaylistDisplay.name(for: playlist), systemImage: Icons.playFill)
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.glass)
                    .disabled(playlist.tracks.isEmpty)
                }
            }
            if editMode.isEditing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done")) {
                        withAnimation { editMode = .inactive }
                    }
                    .fontWeight(.semibold)
                }
            } else if let playlist, playlist.isUserEditable {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !isFavorites(playlist) {
                            let pin = HomePin.playlist(playlist.id)
                            let isPinned = HomePinStore.shared.isPinned(pin)
                            Button {
                                HomePinStore.shared.toggle(pin)
                            } label: {
                                Label(
                                    isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                                    systemImage: isPinned ? "pin.slash" : "pin"
                                )
                            }
                            Divider()
                        }
                        if canEditContent(playlist) {
                            Button("Add Songs", systemImage: "plus") { showingAddSongs = true }
                            Button {
                                withAnimation { editMode = .active }
                            } label: {
                                Label(String(localized: "Edit"), systemImage: "arrow.up.arrow.down")
                            }
                            .disabled(playlist.tracks.isEmpty)
                        }
                        Button {
                            beginRename(playlist)
                        } label: {
                            Label(String(localized: "Rename"), systemImage: Icons.edit)
                        }
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            Label(String(localized: "Delete"), systemImage: Icons.trash)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel(String(localized: "Playlist menu"))
                }
            }
        }
        .alert(String(localized: "Rename Playlist"), isPresented: $showingRenameAlert) {
            TextField(String(localized: "Playlist Name"), text: $renameText)
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Rename")) {
                commitRename()
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(String(localized: "Delete Playlist"), isPresented: $showingDeleteConfirmation) {
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Delete"), role: .destructive) {
                if let playlist {
                    playlistManager.deletePlaylist(playlist)
                    dismiss()
                }
            }
        } message: {
            if let playlist {
                Text(String(
                    localized: "Are you sure you want to delete \"\(PlaylistDisplay.name(for: playlist))\"?"
                ))
            }
        }
        .sheet(isPresented: $showingAddSongs) {
            AddSongsSheet(playlistID: playlistID, playlistManager: playlistManager)
        }
        // Keyed on the loaded track set, not just the playlist: on first open
        // the tracks arrive after this view appears, and a playlist-only key
        // would check the still-empty list and never look again.
        .task(id: playlist.map { "\(tracksTaskID($0))-\($0.tracks.count)" }) {
            await refreshMissingFiles()
        }
        .onAppear {
            PerfSignposts.beginOpenPlaylist()
            if let playlist, !playlist.tracks.isEmpty || playlist.trackCount == 0 {
                PerfSignposts.endOpenPlaylist()
            }
        }
        .onChange(of: playlist?.tracks.count ?? 0) { _, count in
            if count > 0 {
                PerfSignposts.endOpenPlaylist()
            }
        }
        .detailHeaderTint(cacheID: playlistID.uuidString, imageData: playlist?.coverArtworkData, tint: $headerTint)
    }

    // MARK: - Rename

    private func beginRename(_ playlist: Playlist) {
        renameText = playlist.name
        showingRenameAlert = true
    }

    private func commitRename() {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let playlist, !trimmed.isEmpty else { return }
        playlistManager.renamePlaylist(playlist, newName: trimmed)
    }

    // MARK: - Editing

    private func canEditContent(_ playlist: Playlist) -> Bool {
        playlist.type == .regular && playlist.isContentEditable
    }

    /// The manager persists positions and reorders its own rows, which this
    /// screen renders through `initialRows`.
    private func move(_ offsets: IndexSet, to destination: Int, in playlist: Playlist) {
        var ordered = playlist.tracks
        ordered.move(fromOffsets: offsets, toOffset: destination)
        let orderedIDs = ordered.compactMap(\.trackId)
        Task { await playlistManager.applyPlaylistTrackOrder(playlistID: playlist.id, orderedTrackIds: orderedIDs) }
    }

    private func remove(_ offsets: IndexSet, from playlist: Playlist) {
        let removed = offsets.compactMap { playlist.tracks.indices.contains($0) ? playlist.tracks[$0] : nil }
        guard !removed.isEmpty else { return }
        Task { await playlistManager.removeTracksFromPlaylist(tracks: removed, playlistID: playlist.id) }
    }

    // MARK: - Track List

    private func playlistTrackRow(_ track: Track, playlist: Playlist, isFavorites: Bool) -> some View {
        Group {
            if missingPaths.contains(track.url.path) {
                MissingTrackRow(track: track)
                    .songRowListStyle()
            } else {
                TrackRow(
                    track: track,
                    onPlay: { play(track, in: playlist) },
                    playlistManager: playlistManager,
                    libraryManager: libraryManager,
                    playbackManager: playbackManager,
                    menuContext: .playlist(playlist)
                )
                .equatable()
                .songRowListStyle()
            }
        }
        // Favorites keeps its page color under the songs, as in Music; other
        // playlists keep the system row background over their wash.
        .listRowBackground(isFavorites ? Color.clear : nil)
    }

    // MARK: - Header

    @ViewBuilder
    private func header(_ playlist: Playlist, isFavorites: Bool, tracks: [Track]) -> some View {
        if isFavorites {
            FavoritesHeader(
                title: PlaylistDisplay.name(for: playlist),
                subtitle: subtitle(playlist),
                scroll: heroScroll,
                playDisabled: tracks.isEmpty,
                onPlay: { playAll(playlist, tracks: tracks) },
                onShuffle: { shuffleAll(playlist, tracks: tracks) }
            )
        } else {
            artworkHeader(playlist, tracks: tracks)
        }
    }

    private func artworkHeader(_ playlist: Playlist, tracks: [Track]) -> some View {
        let pin = HomePin.playlist(playlist.id)
        let isPinned = HomePinStore.shared.isPinned(pin)
        return DetailHeader(
            onPlay: { playAll(playlist, tracks: tracks) },
            onShuffle: { shuffleAll(playlist, tracks: tracks) },
            playDisabled: tracks.isEmpty,
            title: PlaylistDisplay.name(for: playlist),
            subtitle: subtitle(playlist),
            trailingAction: MusicActionRow.TrailingAction(
                systemImage: isPinned ? "pin.fill" : "pin",
                label: isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                isActive: isPinned,
                action: { HomePinStore.shared.toggle(pin) }
            ),
            artwork: {
                PlaylistArtworkView(
                    playlist: playlist,
                    tracks: LibraryScreenCache.shared.playlistPreviews[playlist.id] ?? tracks,
                    cornerRadius: 12,
                    iconSize: 56
                )
                    .frame(width: 280, height: 280)
            }
        )
    }

    /// The live playlist rows, narrowed to the find text. Nil until a
    /// playlist that has songs has loaded them, so the screen loads first.
    private func rows(_ playlist: Playlist) -> [Track]? {
        if playlist.tracks.isEmpty && playlist.trackCount > 0 { return nil }
        return isFinding ? PlaylistFind.filter(playlist.tracks, query: findText) : playlist.tracks
    }

    /// Favorites opens as Music's Favorite Songs page: the star alone, large,
    /// on a page the color of its tile, instead of a framed cover.
    /// Direct O(1) check — never runs `PlaylistSource` regex/string matching.
    private func isFavorites(_ playlist: Playlist) -> Bool {
        playlist.type == .smart && playlist.name == DefaultPlaylists.favorites
    }

    /// "N songs" plus the total duration once tracks are loaded, mirroring the macOS header.
    private func subtitle(_ playlist: Playlist) -> String {
        let count = TrackCountText.songs(playlist.trackCount)
        if playlist.trackCount > 0, !playlist.tracks.isEmpty {
            return "\(count) • \(playlist.formattedTotalDuration)"
        }
        return count
    }

    // MARK: - Loading

    private func tracksTaskID(_ playlist: Playlist) -> String {
        "\(playlistID)-\(playlist.dateModified.timeIntervalSince1970)"
    }

    private func loadTracks(_ playlist: Playlist) async -> [Track] {
        if playlist.tracks.isEmpty {
            if playlist.type == .smart {
                await playlistManager.loadSmartPlaylistTracks(playlist)
            } else {
                await playlistManager.loadPlaylistTracks(for: playlist.id)
            }
        }
        return playlistManager.playlists.first { $0.id == playlistID }?.tracks ?? []
    }

    /// Computes which track files are missing from disk. One cheap pass over
    /// the list on open and on every track-set change, so a returned file
    /// revives its row without any reordering. Path building happens inside
    /// the detached task so the main thread never walks the track list.
    private func refreshMissingFiles() async {
        guard let playlist else {
            if !missingPaths.isEmpty { missingPaths = [] }
            return
        }

        let tracks = playlist.tracks
        guard !tracks.isEmpty else {
            if !missingPaths.isEmpty { missingPaths = [] }
            return
        }

        // Wait past the navigation zoom transition so disk `stat()` calls never
        // contend with first-frame layout and cell creation.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }

        let missing = await Task.detached(priority: .background) {
            Set(tracks.map(\.url.path).filter { !FileManager.default.fileExists(atPath: $0) })
        }.value

        guard !Task.isCancelled else { return }
        if missingPaths != missing {
            missingPaths = missing
        }
    }

    // MARK: - Playback

    private func play(_ track: Track, in playlist: Playlist) {
        playlistManager.play(track, source: .playlist(playlist))
    }

    private func playAll(_ playlist: Playlist, tracks: [Track]) {
        guard let first = tracks.first else { return }
        playlistManager.play(first, source: .playlist(playlist))
    }

    private func shuffleAll(_ playlist: Playlist, tracks: [Track]) {
        playlistManager.playTrackShuffled(tracks)
        playlistManager.currentQueueSource = .playlist
        playlistManager.queueSourceName = playlist.name
    }
}

// MARK: - Missing Track Row

/// A track whose audio file is gone from disk. Rendered in place of TrackRow,
/// dimmed and inert, so the playlist keeps its order and the row still names
/// the track. Returns to a normal TrackRow once the file is back.
private struct MissingTrackRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                Image(systemName: Icons.questionmarkCircle)
                    .font(.body)
                    .foregroundColor(.secondary)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body)
                    .lineLimit(1)
                Text(String(localized: "File not found"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .opacity(0.5)

            Spacer(minLength: 8)
        }
    }
}

private struct PlaylistSurfaceModifier: ViewModifier {
    let isFavorites: Bool
    let tint: Color?
    let scroll: FavoritesHeroScroll

    func body(content: Content) -> some View {
        if isFavorites {
            content.favoritesPageSurface(scroll: scroll)
        } else {
            content.detailPageWash(tint)
        }
    }
}
