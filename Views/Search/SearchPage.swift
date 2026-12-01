import SwiftUI

/// Search, a sidebar section as in the Music app: native centered toolbar search
/// field, then artists and albums as shelves that open their pages and the
/// matching songs as a track table. The field edits `LibraryManager.globalSearchText`.
struct SearchPage: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    /// Flips to true when ⌘F asks for the cursor in the field.
    var shouldFocusField = false
    let onOpen: (any Entity) -> Void

    @State private var selectedTrackID: String?
    @State private var trackTableSortOrder: [KeyPathComparator<Track>] = []
    @State private var isSearchPresented = false

    /// Results are capped per shelf; the songs table holds everything else.
    private static let shelfLimit = 20
    private static let margin: CGFloat = 24

    private var query: String {
        libraryManager.globalSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// FTS5 needs at least two characters (LibrarySearch); the shelves follow it.
    private var isSearching: Bool { query.count >= 2 }

    private var artists: [ArtistEntity] {
        guard isSearching else { return [] }
        return Array(libraryManager.artistEntities.filter { $0.name.localizedCaseInsensitiveContains(query) }
            .prefix(Self.shelfLimit))
    }

    private var albums: [AlbumEntity] {
        guard isSearching else { return [] }
        return Array(libraryManager.albumEntities.filter { $0.name.localizedCaseInsensitiveContains(query) }
            .prefix(Self.shelfLimit))
    }

    private var tracks: [Track] {
        isSearching ? libraryManager.searchResults : []
    }

    var body: some View {
        let artists = artists
        let albums = albums
        let tracks = tracks

        VStack(alignment: .leading, spacing: 20) {
            if !artists.isEmpty {
                EntityShelf(title: LibraryFilterType.artists.pluralDisplayName, horizontalInset: Self.margin) {
                    ForEach(artists) { artist in
                        EntityTile(entity: artist, subtitle: String(localized: "\(artist.trackCount) songs"), size: 120) {
                            onOpen(artist)
                        }
                    }
                }
            }

            if !albums.isEmpty {
                EntityShelf(title: LibraryFilterType.albums.pluralDisplayName, horizontalInset: Self.margin) {
                    ForEach(albums) { album in
                        EntityTile(entity: album, subtitle: album.artistName, size: 120) {
                            onOpen(album)
                        }
                    }
                }
            }

            if !tracks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Songs")
                        .font(.title2.bold())
                        .padding(.horizontal, Self.margin)
                    TrackView(
                        tracks: tracks,
                        selectedTrackID: $selectedTrackID,
                        playlistID: nil,
                        entityID: nil,
                        sortOrder: $trackTableSortOrder,
                        onPlayTrack: { track in
                            playlistManager.playTrack(track, fromTracks: tracks)
                            playlistManager.currentQueueSource = .library
                        },
                        contextMenuItems: { track, _ in
                            TrackContextMenu.createMenuItems(
                                for: track,
                                playlistManager: playlistManager,
                                currentContext: .library
                            )
                        }
                    )
                }
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .searchable(
            text: $libraryManager.globalSearchText,
            isPresented: $isSearchPresented,
            placement: .toolbarPrincipal,
            prompt: Text("Artists, Albums, Songs")
        )
        .onAppear {
            if shouldFocusField {
                isSearchPresented = true
            }
        }
        .onChange(of: shouldFocusField) { _, shouldFocus in
            if shouldFocus {
                isSearchPresented = true
            }
        }
        .overlay {
            if query.isEmpty {
                ContentUnavailableView(
                    String(localized: "Search"),
                    systemImage: Icons.magnifyingGlass,
                    description: Text(String(localized: "Artists, Albums, Songs"))
                )
            } else if !isSearching {
                ContentUnavailableView(
                    String(localized: "Keep Typing"),
                    systemImage: Icons.magnifyingGlass,
                    description: Text(String(localized: "Enter at least two characters to search your library."))
                )
            } else if artists.isEmpty && albums.isEmpty && tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}
