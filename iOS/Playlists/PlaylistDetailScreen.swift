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

    @EnvironmentObject var libraryManager: LibraryManager
    @Environment(\.dismiss)
    private var dismiss

    @State private var dialog: PlaylistDialog = .none
    @State var missingPaths: Set<String> = []
    @State private var headerTint: Color?
    @State var heroScroll = FavoritesHeroScroll()
    @State private var headerScrolledAway = false
    /// Apple Music's Edit: handles for reordering and delete circles. Drag
    /// reorder and swipe delete also work outside it.
    @State private var editMode = EditMode.inactive
    /// Music's search in a playlist, pulled down from under the bar.
    @State var findText = ""

    private static let headerScrollAway: CGFloat = 380
    /// Well past the point where the stretched hero star (`offset(y: push * 0.4)`)
    /// has cleared the top of the screen, so clamping never causes a speed jump.
    private static let heroScrollClamp: CGFloat = 1_000

    private struct ScrollState: Equatable {
        let headerScrolledAway: Bool
        let heroOffset: CGFloat
    }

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

    var isFinding: Bool {
        !findText.allSatisfy(\.isWhitespace)
    }

    var playlist: Playlist? {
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
                                        Button("Add Songs") { dialog = .addSongs }.buttonStyle(.borderedProminent)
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
                .onScrollGeometryChange(for: ScrollState.self) { geometry in
                    let offset = geometry.contentOffset.y + geometry.contentInsets.top
                    return ScrollState(
                        headerScrolledAway: offset > Self.headerScrollAway,
                        heroOffset: favorites ? min(offset, Self.heroScrollClamp) : 0
                    )
                } action: { _, state in
                    if favorites, heroScroll.offset != state.heroOffset {
                        heroScroll.offset = state.heroOffset
                    }
                    if state.headerScrolledAway != headerScrolledAway {
                        withAnimation(.snappy) { headerScrolledAway = state.headerScrolledAway }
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
                    PlaylistDetailMenu(
                        playlist: playlist,
                        isFavorites: isFavorites(playlist),
                        canEditContent: canEditContent(playlist),
                        onAddSongs: { dialog = .addSongs },
                        onEnterEditMode: { withAnimation { editMode = .active } },
                        onRename: { dialog = .rename(playlist.name) },
                        onDelete: { dialog = .deleteConfirmation }
                    )
                }
            }
        }
        .modifier(PlaylistDialogsModifier(
            playlistID: playlistID,
            playlist: playlist,
            playlistManager: playlistManager,
            dialog: $dialog
        ) { dismiss() })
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
}
