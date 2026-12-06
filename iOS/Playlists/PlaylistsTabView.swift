//
// PlaylistsTabView (iOS)
//
// Personal playlists, imported collections grouped by source, then the
// unlabelled import ("Все треки"). Favorites lives on Home.
//
// The service's mark rides in the section header, once, next to its name;
// rows carry a 48 pt cover — the playlist's own artwork when it has one,
// otherwise the 2x2 preview mosaic — plus name and track count.
//
// Creating and importing (M3U) share the menu beside the settings gear; the
// top left belongs to the title. A tap opens the playlist's detail screen.
//

import SwiftUI

struct PlaylistsTabView: View {
    @EnvironmentObject private var libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    @ObservedObject private var playlistCatalog: PlaylistCatalogObservation

    @Binding var showingPlaylistImporter: Bool
    @Binding var showingSettings: Bool

    @ObservedObject private var screenCache = LibraryScreenCache.shared
    @Namespace private var zoomNamespace

    init(
        playlistManager: PlaylistManager,
        playbackManager: PlaybackManager,
        showingPlaylistImporter: Binding<Bool>,
        showingSettings: Binding<Bool>
    ) {
        self.playlistManager = playlistManager
        self.playbackManager = playbackManager
        playlistCatalog = playlistManager.catalogObservation
        _showingPlaylistImporter = showingPlaylistImporter
        _showingSettings = showingSettings
    }

    var body: some View {
        NavigationStack {
            List {
                if !ownPlaylists.isEmpty {
                    Section {
                        playlistRows(ownPlaylists)
                    }
                }
                ForEach(PlaylistSource.allCases, id: \.title) { source in
                    let playlists = source.members(of: displayPlaylists)
                    if !playlists.isEmpty {
                        Section {
                            playlistRows(playlists)
                        } header: {
                            sourceHeader(source)
                        }
                    }
                }
                if !otherImports.isEmpty {
                    Section {
                        playlistRows(otherImports)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .rootTitle(String(localized: "Playlists"))
            .navigationDestination(for: LibraryDestination.self) { destination in
                switch destination {
                case .playlist(let playlistID):
                    PlaylistDetailScreen(
                        playlistID: playlistID,
                        playlistManager: playlistManager,
                        playbackManager: playbackManager,
                        playlistCatalog: playlistCatalog
                    )
                    .detailZoomDestination(.playlist(playlistID), in: zoomNamespace)
                case .category, .tracks, .allTracks, .artist, .album:
                    EmptyView()
                }
            }
            // The top-left is the title's, as it is in every other tab, so
            // creating and importing share one menu on the right beside the
            // gear rather than each claiming a corner.
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            playlistManager.showCreatePlaylistModal()
                        } label: {
                            Label(String(localized: "New Playlist"), systemImage: "plus")
                        }
                        Button {
                            showingPlaylistImporter = true
                        } label: {
                            Label(String(localized: "Import Playlists"), systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel(String(localized: "Playlist menu"))
                }
                SettingsToolbarItem(showingSettings: $showingSettings)
            }
            .overlay {
                if isEmpty, libraryManager.shouldShowMainUI {
                    ContentUnavailableView {
                        Label(String(localized: "No Music"), systemImage: Icons.musicNoteList)
                    } description: {
                        Text(String(localized: "Add music files to the Petrichor folder in the Files app"))
                            .foregroundStyle(Color.secondaryText)
                    }
                }
            }
        }
    }

    private var isEmpty: Bool {
        playlistCatalog.playlists.isEmpty
    }

    /// Smart playlists in the manager's order, minus Favorites (it lives on
    /// Home), then user playlists sorted by their stored name — which keeps
    /// the export numbering as the order inside each source section even
    /// though the numbers are not shown.
    private var displayPlaylists: [Playlist] {
        let smart = playlistCatalog.playlists.filter {
            $0.type == .smart && $0.name != DefaultPlaylists.favorites
        }
        let regular = playlistCatalog.playlists
            .filter { $0.type == .regular && !PlaylistSource.isHidden($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return smart + regular
    }

    private var ownPlaylists: [Playlist] {
        displayPlaylists.filter { $0.isUserEditable && !PlaylistSource.isImported($0) }
    }

    private var otherImports: [Playlist] {
        displayPlaylists.filter { PlaylistSource.isImported($0) && PlaylistSource.of($0) == nil }
    }

    /// The service's mark belongs to the section, not to its rows: repeated
    /// down a list under a header that already names the service it is pure
    /// noise, and it costs every row the cover mosaic that tells them apart.
    private func sourceHeader(_ source: PlaylistSource) -> some View {
        HStack(spacing: 7) {
            // The logo carries the same name as the text; VoiceOver read
            // "Spotify, Spotify".
            PlaylistSourceLogo(source: source, cornerRadius: 5)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(source.title)
        }
    }

    private func playlistRows(_ playlists: [Playlist]) -> some View {
        ForEach(playlists) { playlist in
            NavigationLink(value: LibraryDestination.playlist(playlist.id)) {
                PlaylistRowView(
                    playlist: playlist,
                    previewTracks: screenCache.playlistPreviews[playlist.id] ?? []
                )
                .detailZoomSource(.playlist(playlist.id), in: zoomNamespace, cornerRadius: 8)
            }
            .task(id: "\(playlist.dateModified)-\(libraryManager.libraryRevision)") {
                await LibraryScreenCache.shared.preparePlaylist(playlist, library: libraryManager, manager: playlistManager)
            }
            .contextMenu {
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
            }
            // Vertical insets are not decoration: at zero the covers of
            // consecutive rows touch, and a column of identical service marks
            // reads as one tall block instead of three rows.
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }
}

// MARK: - Playlist Row

/// The row: cover (own artwork, service mark or preview mosaic), name, count.
private struct PlaylistRowView: View {
    let playlist: Playlist
    let previewTracks: [Track]

    var body: some View {
        HStack(spacing: 12) {
            artwork
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(PlaylistDisplay.name(for: playlist))
                    .font(.body)
                    .lineLimit(1)
                Text(TrackCountText.songs(playlist.trackCount))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(height: 48)
    }

    /// Cover precedence: the playlist's own artwork, then the cover its pinned
    /// entry gives it, then the 2x2 preview mosaic. Which service a row came
    /// from is the section header's job, not the row's.
    private var artwork: some View {
        PlaylistArtworkView(playlist: playlist, tracks: previewTracks)
    }
}
