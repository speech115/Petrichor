import SwiftUI

struct EntityDetailView: View {
    struct AlbumReleaseInfo {
        let date: String?
        let copyright: String?
    }

    let entity: LibraryEntity
    let onBack: (() -> Void)?

    @EnvironmentObject var playlistManager: PlaylistManager
    @EnvironmentObject var libraryManager: LibraryManager
    @State var tracks: [Track] = []
    @State var selectedTrackID: String?
    @State var isLoading = true
    @State var showsTrackNumbers = true
    @State var isArtworkHovered = false
    @State var showingImagePicker = false
    @State var showingBioPopover = false
    @State var searchText = ""
    @State var overrideArtworkData: Data?
    /// Full-size cover or artist photo, read from the database when the page
    /// opens: the entity cache carries no artwork.
    @State var artworkData: Data?
    @State var artworkDeleted = false
    @State var artistBio: String?
    /// The album's release date and copyright, from its first song's full tags.
    @State var albumRelease: AlbumReleaseInfo?

    init(entity: LibraryEntity, onBack: (() -> Void)? = nil) {
        self.entity = entity
        self.onBack = onBack
    }

    @AppStorage("trackTableRowSize")
    private var trackTableRowSize: TableRowSize = .expanded

    @State var trackTableSortOrder = [KeyPathComparator(\Track.title)]

    var body: some View {
        Group {
            if let list = trackList() {
                // Whole page scrolls with the songs, matching PlaylistDetailView
                // and Apple Music's album/artist pages.
                list.ignoresSafeArea(.container, edges: .top)
            } else {
                VStack(spacing: 0) {
                    entityHeader
                    nonListContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar { entityToolbar }
        .onAppear {
            loadTracks()
        }
        .onChange(of: entity.id) { oldValue, newValue in
            if oldValue != newValue {
                searchText = ""
                loadTracks()
            }
        }
    }

    // MARK: - Toolbar

    private var searchPlaceholder: String {
        entity.isArtist ? String(localized: "Find in Artist") : String(localized: "Find in Album")
    }

    @ToolbarContentBuilder private var entityToolbar: some ToolbarContent {
        if let onBack {
            ToolbarItem(placement: .navigation) {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .help("Back")
            }
        }

        ToolbarItemGroup(placement: .automatic) {
            Menu {
                Button("Play", systemImage: Icons.playFill) { playEntity() }
                Button("Shuffle", systemImage: Icons.shuffleFill) { playEntity(shuffle: true) }
                if entity.isArtist {
                    Divider()
                    Button("Update image", systemImage: "photo") {
                        showingImagePicker = true
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("More")

            if entity.isArtist {
                TrackTableOptionsDropdown(
                    sortOrder: $trackTableSortOrder,
                    tableRowSize: $trackTableRowSize,
                    isToolbarItem: true
                )
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .automatic) {
            SearchInputField(
                text: $searchText,
                placeholder: searchPlaceholder,
                fontSize: 13,
                controlSize: .large
            )
            .frame(width: 327)
        }
    }

    // MARK: - Content

    private var visibleTracks: [Track] {
        PlaylistFind.filter(tracks, query: searchText)
    }

    private func trackList() -> TrackView? {
        let filtered = visibleTracks
        guard !isLoading, !filtered.isEmpty else { return nil }
        return TrackView(
            tracks: filtered,
            selectedTrackID: $selectedTrackID,
            playlistID: nil,
            entityID: entity.id,
            layout: entity.isArtist ? .standard : .album,
            showsTrackNumbers: showsTrackNumbers,
            sortOrder: $trackTableSortOrder,
            onPlayTrack: { track in
                playTrack(track)
            },
            contextMenuItems: { track, _ in
                TrackContextMenu.createMenuItems(
                    for: track,
                    playlistManager: playlistManager,
                    currentContext: .library
                )
            },
            pageHeader: AnyView(entityHeader),
            pageFooter: entity.isArtist ? nil : AnyView(albumFooter)
        )
    }

    @ViewBuilder private var nonListContent: some View {
        if isLoading {
            loadingView
        } else if !tracks.isEmpty, visibleTracks.isEmpty {
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyView
        }
    }
}

// MARK: - Preview

#Preview("Artist Detail") {
    let artist = ArtistEntity(name: "Test Artist", trackCount: 10)

    return EntityDetailView(
        entity: .artist(artist),
    ) {}
    .environmentObject(LibraryManager())
    .environmentObject(PlaybackManager(libraryManager: LibraryManager(), playlistManager: PlaylistManager()))
    .environmentObject(PlaylistManager())
    .frame(height: 600)
}

#Preview("Album Detail") {
    let album = AlbumEntity(name: "The Dark Side of the Moon", trackCount: 10, year: "1973")

    return EntityDetailView(
        entity: .album(album),
    ) {}
    .environmentObject(LibraryManager())
    .environmentObject(PlaybackManager(libraryManager: LibraryManager(), playlistManager: PlaylistManager()))
    .environmentObject(PlaylistManager())
    .frame(height: 600)
}
