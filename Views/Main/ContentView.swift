import SwiftUI

/// The library browser's state, kept here so it survives section switches.
/// Each column's derived list stays its own state, so recomputing one does not
/// re-run the other column.
private struct LibraryBrowserState {
    var filterItem: LibraryFilterItem?
    var pendingSelection: LibraryFilterRequest?
    var pendingFilter: LibraryFilterRequest?
    var selectedSidebarItem: LibrarySidebarItem?
    var listSearch = ""
    var listAscending = true
}

struct ContentView: View {
    /// Action/navigation dependencies are plain references so playback ticks,
    /// volume changes, queue advances, and lazy playlist loads never rebuild
    /// the entire main window.
    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @EnvironmentObject var libraryManager: LibraryManager

    @State private var selectedTab: Sections = .home
    @State private var rightSidebarContent = MainWindowInspector.restoredContent
    /// An album or artist page shown over the current section, with a back button.
    @State private var detailEntity: (any Entity)?
    @State private var windowDelegate = WindowDelegate()
    @State private var searchFieldFocus: SearchPage.FieldFocus = .automatic

    // Sidebar selection state (owned here, passed as bindings to sidebars + content views)
    @State private var selectedPlaylist: Playlist?
    @AppStorage("librarySelectedFilterType")
    private var libraryFilterType: LibraryFilterType = .artists
    @State private var library = LibraryBrowserState()
    @State private var libraryFilteredItems: [LibraryFilterItem] = []
    @State private var libraryCachedTracks: [Track] = []

    var body: some View {
        // No divider under the title bar, as in the Music app: the sidebar's
        // material runs up to the window's top edge around the window buttons.
        mainContentArea
        .modifier(MainWindowInspector(
            rightSidebarContent: $rightSidebarContent,
            playbackManager: playbackManager,
            playlistManager: playlistManager
        ))
        .onKeyPress(.space) {
            guard !isCurrentlyEditingText(), playbackManager.currentTrack != nil else {
                return .ignored
            }
            DispatchQueue.main.async {
                playbackManager.togglePlayPause()
            }
            return .handled
        }
        .frame(minWidth: 1000, minHeight: 600)
        .modifier(MainWindowImmersive(playbackManager: playbackManager))
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        #if DEBUG
        // Parity measurements open straight on a page: `-parityPlaylist "<name>"`.
        .onReceive(playlistManager.metadataObservation.$playlists) { playlists in
            guard selectedPlaylist == nil,
                  let name = UserDefaults.standard.string(forKey: "parityPlaylist"),
                  let playlist = playlists.first(where: { $0.name == name })
            else { return }
            selectedPlaylist = playlist
            selectedTab = .playlists
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .focusSearchField)) { _ in
            // Search is a sidebar section, as in the Music app: ⌥⌘F opens it
            // and puts the cursor in its field.
            selectedTab = .search
            searchFieldFocus = .searchField(UUID())
        }
        .onReceive(NotificationCenter.default.publisher(for: .goToLibraryFilter)) { notification in
            if let filterType = notification.userInfo?["filterType"] as? LibraryFilterType,
               let filterValue = notification.userInfo?["filterValue"] as? String {
                goToLibraryFilter(filterType, value: filterValue, albumId: notification.userInfo?["albumId"] as? Int64)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToPlaylists)) { notification in
            if let playlistID = notification.userInfo?["playlistID"] as? UUID {
                showPlaylist(id: playlistID)
            }
        }
        .onChange(of: selectedTab) { oldTab, _ in
            // Any section change (a new playlist, a search) leaves the page.
            detailEntity = nil
            // The query also filters the library browser, so it stays on the
            // Search page and does not follow into other sections.
            if oldTab == .search {
                libraryManager.globalSearchText = ""
            }
        }
        .onChange(of: libraryManager.globalSearchText) { _, newValue in
            if !newValue.isEmpty {
                detailEntity = nil
            }
        }
        .background(WindowAccessor(windowDelegate: windowDelegate))
        .navigationTitle("")
        .modifier(MainWindowSheets())
    }

    // MARK: - View Components

    @ViewBuilder private var mainContentArea: some View {
        if !libraryManager.shouldShowMainUI {
            NoMusicEmptyStateView(context: .mainWindow)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Native NavigationSplitView gives macOS 26/27's floating Liquid Glass
            // sidebar, automatic toolbar boundaries and native resize behavior.
            NavigationSplitView {
                leftSidebar
                    .frame(minWidth: 200)
                    .toolbar(removing: .sidebarToggle)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 200, max: 320)
            } detail: {
                sectionContent
                    // The player floats over the content column, as in the
                    // Music app: lists keep scrolling under it, and their
                    // last rows stop above it (track tables reserve the same
                    // space in `TrackTable`).
                    .contentMargins(.bottom, PlayerView.reservedHeight, for: .scrollContent)
                    .overlay(alignment: .bottom) {
                        playerCapsule
                    }
                    // Keep unified toolbar height steady across all pages and push
                    // trailing page actions to the right edge.
                    .toolbar {
                        ToolbarSpacer(.flexible)
                    }
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
    }

    private var leftSidebar: some View {
        MainSidebarView(
            playlistManager: playlistManager,
            selectedTab: $selectedTab,
            selectedPlaylist: $selectedPlaylist,
            isShowingPage: detailEntity != nil
        ) {
            detailEntity = nil
        }
    }

    private var sectionContent: some View {
        ZStack {
            if let entity = detailEntity {
                EntityDetailView(entity: entity) {
                    detailEntity = nil
                }
                .id(entity.id)
            } else {
                switch selectedTab {
                case .home:
                    HomePage(
                        onOpenEntity: { entity in
                            // The shelf's album carries only a thumbnail; the library's has the cover.
                            if let album = entity as? AlbumEntity {
                                detailEntity = libraryManager.albumEntities.first { $0.albumId == album.albumId } ?? album
                            } else {
                                detailEntity = entity
                            }
                        },
                        onOpenPlaylist: { playlist in
                            selectedPlaylist = playlist
                            selectedTab = .playlists
                        }
                    )

                case .library where libraryFilterType == .albums:
                    AlbumsGridPage { detailEntity = $0 }

                case .library:
                    HSplitView {
                        LibrarySidebarView(
                            selectedFilterType: $libraryFilterType,
                            selectedFilterItem: $library.filterItem,
                            pendingSelection: $library.pendingSelection,
                            filteredItems: $libraryFilteredItems,
                            selectedSidebarItem: $library.selectedSidebarItem,
                            searchText: $library.listSearch,
                            sortAscending: $library.listAscending
                        )
                        // The Music app's artist column is 300 pt.
                        .frame(width: 300)

                        LibraryView(
                            selectedFilterType: $libraryFilterType,
                            selectedFilterItem: $library.filterItem,
                            pendingSelection: $library.pendingSelection,
                            cachedFilteredTracks: $libraryCachedTracks,
                            pendingFilter: $library.pendingFilter,
                            listSearchText: $library.listSearch,
                            listSortAscending: $library.listAscending
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                case .playlists:
                    PlaylistsView(playlistManager: playlistManager, selectedPlaylist: $selectedPlaylist)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .search:
                    SearchPage(fieldFocus: searchFieldFocus) { detailEntity = $0 }

                case .discover:
                    DiscoverView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var playerCapsule: some View {
        PlayerView(playbackManager: playbackManager, playlistManager: playlistManager, rightSidebarContent: $rightSidebarContent)
            .padding(.horizontal, 16)
            .padding(.bottom, PlayerView.bottomMargin)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Helper Methods

    /// Artists and albums open their own page, as on the iPhone; other filters
    /// (genres, years, composers) open the column browser.
    private func goToLibraryFilter(_ filterType: LibraryFilterType, value: String, albumId: Int64?) {
        if let entity = detailPage(for: filterType, value: value, albumId: albumId) {
            detailEntity = entity
            return
        }
        detailEntity = nil
        withAnimation(.easeInOut(duration: AnimationDuration.standardDuration)) {
            selectedTab = .library
            library.pendingFilter = LibraryFilterRequest(filterType: filterType, value: value, albumId: albumId)
        }
    }

    private func detailPage(for filterType: LibraryFilterType, value: String, albumId: Int64?) -> (any Entity)? {
        switch filterType {
        case .artists:
            return libraryManager.artistEntities.first { $0.name == value }
                ?? ArtistEntity(name: value, trackCount: 0)
        case .albums:
            if let albumId, let album = libraryManager.albumEntities.first(where: { $0.albumId == albumId }) {
                return album
            }
            return libraryManager.albumEntities.first { $0.name == value }
        default:
            return nil
        }
    }

    private func showPlaylist(id playlistID: UUID) {
        // Only animate tab switch if not already on playlists
        if selectedTab != .playlists {
            withAnimation(.easeInOut(duration: AnimationDuration.standardDuration)) {
                selectedTab = .playlists
            }
        }
        // Select the playlist in the sidebar
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(name: .selectPlaylist, object: nil, userInfo: ["playlistID": playlistID])
        }
    }

    private func isCurrentlyEditingText() -> Bool {
        guard let firstResponder = NSApp.keyWindow?.firstResponder else {
            return false
        }
        return firstResponder is NSText || (firstResponder as? NSTextField)?.isEditable == true
    }
}

// MARK: - Preview

#Preview {
    let coordinator = AppCoordinator()
    NotificationManager.shared.isActivityInProgress = true
    coordinator.libraryManager.folders = [Folder(url: URL(fileURLWithPath: "/Music"))]
    return ContentView(
        playbackManager: coordinator.playbackManager,
        playlistManager: coordinator.playlistManager
    )
        .environmentObject(coordinator.playbackManager)
        .environmentObject(coordinator.libraryManager)
        .environmentObject(coordinator.playlistManager)
}
