import SwiftUI

/// The main window's single sidebar, laid out as in the Music app: Search,
/// Home and Discover on top, the library's browsers, then the playlists with
/// imports grouped under their service the way the iPhone's Playlists tab
/// groups them. Picking a row sets
/// the section shown in the center and that section's own selection.
struct MainSidebarView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    @ObservedObject private var playlistMetadata: PlaylistMetadataObservation

    @Binding var selectedTab: Sections
    @Binding var selectedPlaylist: Playlist?
    /// An album or artist page covers the center: no row is selected then,
    /// so clicking the row it came from opens that row again.
    let isShowingPage: Bool
    /// Called whenever a row is picked.
    let onSelect: () -> Void

    init(
        playlistManager: PlaylistManager,
        selectedTab: Binding<Sections>,
        selectedPlaylist: Binding<Playlist?>,
        isShowingPage: Bool,
        onSelect: @escaping () -> Void
    ) {
        self.playlistManager = playlistManager
        playlistMetadata = playlistManager.metadataObservation
        _selectedTab = selectedTab
        _selectedPlaylist = selectedPlaylist
        self.isShowingPage = isShowingPage
        self.onSelect = onSelect
    }

    /// The library browser's column, shared with ContentView's library section.
    @AppStorage("librarySelectedFilterType")
    private var libraryFilterType: LibraryFilterType = .artists

    /// Section titles folded away, as the Music app's sidebar keeps them.
    @AppStorage("sidebarCollapsedSections")
    private var collapsedSections: String = ""

    @State private var collageArtwork: [UUID: SidebarItemArtwork] = [:]
    @State private var playlistToDelete: Playlist?
    @State private var showingDeleteConfirmation = false

    var body: some View {
        // Native selection, as the Music app's sidebar: the whole row takes the
        // click and selects on mouse down, with the system highlight and arrow keys.
        List(selection: selection) {
            let displayed = displayedPlaylists

            Section {
                sectionRow(.search)
                sectionRow(.home)
                sectionRow(.discover)
            }

            Section(isExpanded: expanded("library")) {
                ForEach(Self.libraryRows, id: \.self) { filterType in
                    SidebarRowLabel(item: LibrarySidebarRowItem(filterType: filterType))
                        .tag(Selection.library(filterType))
                }
            } header: {
                SidebarSectionHeader(text: Text("Library"))
            }

            Section(isExpanded: expanded("playlists")) {
                playlistRows(displayed.filter { !$0.isUserEditable })
                playlistRows(displayed.filter { $0.isUserEditable && !PlaylistSource.isImported($0) })
            } header: {
                // No "+": new playlists come from the File menu, as in the Music app.
                SidebarSectionHeader(text: Text("Playlists"))
            }

            ForEach(PlaylistSource.allCases, id: \.title) { source in
                let playlists = source.members(of: displayed)
                if !playlists.isEmpty {
                    Section(isExpanded: expanded("source-\(source.title)")) {
                        playlistRows(playlists, movable: false)
                    } header: {
                        SidebarSectionHeader(text: Text(verbatim: source.title))
                    }
                }
            }

            let otherImports = displayed.filter {
                PlaylistSource.isImported($0) && PlaylistSource.of($0) == nil
            }
            if !otherImports.isEmpty {
                Section {
                    playlistRows(otherImports)
                }
            }
        }
        .listStyle(.sidebar)
        .task(id: displayedPlaylists.map(\.id)) {
            await warmCollageArtwork()
            await preloadPlaylistTracks()
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectPlaylist)) { notification in
            if let playlistID = notification.userInfo?["playlistID"] as? UUID,
               let playlist = playlistManager.playlists.first(where: { $0.id == playlistID }) {
                selectedPlaylist = playlist
            }
        }
        .alert("Delete Playlist", isPresented: $showingDeleteConfirmation) {
            Button("Cancel", role: .cancel) {
                playlistToDelete = nil
            }
            Button("Delete", role: .destructive) {
                if let playlist = playlistToDelete {
                    playlistManager.deletePlaylist(playlist)
                    if selectedPlaylist?.id == playlist.id {
                        selectedPlaylist = nil
                    }
                    playlistToDelete = nil
                }
            }
        } message: {
            if let playlist = playlistToDelete {
                Text("Are you sure you want to delete \"\(PlaylistDisplay.name(for: playlist))\"? This action cannot be undone.")
            }
        }
    }

    // MARK: - Rows

    private enum Selection: Hashable {
        case section(Sections)
        case library(LibraryFilterType)
        case playlist(UUID)
    }

    /// The library browsers the sidebar lists. Album artists, genres and years
    /// stay reachable from the library column's view switcher.
    private static let libraryRows: [LibraryFilterType] = [.artists, .albums]

    private var selection: Binding<Selection?> {
        Binding {
            guard !isShowingPage else { return nil }
            switch selectedTab {
            case .home, .discover, .search: return .section(selectedTab)
            case .library: return .library(libraryFilterType)
            case .playlists: return selectedPlaylist.map { .playlist($0.id) }
            }
        } set: { newValue in
            switch newValue {
            case .section(let section):
                selectedTab = section
            case .library(let filterType):
                libraryFilterType = filterType
                selectedTab = .library
            case .playlist(let id):
                guard let playlist = playlistManager.playlists.first(where: { $0.id == id }) else { return }
                selectedPlaylist = playlist
                selectedTab = .playlists
            case nil:
                return
            }
            onSelect()
        }
    }

    private func sectionRow(_ section: Sections) -> some View {
        SidebarRowLabel(item: SectionSidebarItem(section: section))
            .tag(Selection.section(section))
    }

    /// Service sections keep their pinned order, as on the iPhone, so only
    /// the user's own rows can be dragged.
    private func playlistRows(_ playlists: [Playlist], movable: Bool = true) -> some View {
        let items = playlists.map {
            PlaylistSidebarItem(playlist: $0, artworkOverride: collageArtwork[$0.id])
        }
        return ForEach(items) { item in
            SidebarRowLabel(item: item)
                .tag(Selection.playlist(item.playlist.id))
                .moveDisabled(!movable || !item.playlist.isUserEditable)
                .contextMenu {
                    ForEach(playlistMenuItems(for: item.playlist), id: \.id) { menuItem in
                        ContextMenuItemView(item: menuItem)
                    }
                }
        }
        .onMove { offsets, destination in
            var reordered = items.map(\.playlist)
            reordered.move(fromOffsets: offsets, toOffset: destination)
            handlePlaylistReorder(reordered)
        }
    }

    /// A section's fold state; a section header shows its chevron on hover.
    private func expanded(_ key: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedSections.split(separator: "\n").contains(Substring(key)) },
            set: { isExpanded in
                var keys = Set(collapsedSections.split(separator: "\n").map(String.init))
                if isExpanded { keys.remove(key) } else { keys.insert(key) }
                collapsedSections = keys.sorted().joined(separator: "\n")
            }
        )
    }

    // MARK: - Data

    /// Same rules as the iOS Playlists tab: only Favorites among the built-in
    /// smart playlists (Top 25 Most/Recently Played stay on Home), and no
    /// exports a strict service section leaves out.
    private var displayedPlaylists: [Playlist] {
        playlistMetadata.playlists.filter { playlist in
            guard playlist.type == .smart, !playlist.isUserEditable else {
                return !PlaylistSource.isHidden(playlist)
            }
            return playlist.name == DefaultPlaylists.favorites
        }
    }

    private func warmCollageArtwork() async {
        let database = libraryManager.databaseManager
        let playlists = displayedPlaylists.filter {
            PlaylistSidebarArtwork.resolve(for: $0) == nil
        }
        var updates: [UUID: SidebarItemArtwork] = [:]
        for playlist in playlists {
            if let artwork = await PlaylistSidebarArtwork.resolveOrWarmCollage(
                for: playlist,
                database: database
            ), case .data = artwork {
                updates[playlist.id] = artwork
            }
        }
        guard !updates.isEmpty else { return }
        collageArtwork.merge(updates) { _, new in new }
    }

    /// Loads every sidebar playlist's tracks in the background, so opening one
    /// shows its table at once instead of waiting on the database.
    private func preloadPlaylistTracks() async {
        for playlist in displayedPlaylists where playlist.tracks.isEmpty {
            guard !Task.isCancelled else { return }
            if playlist.type == .smart {
                await playlistManager.loadSmartPlaylistTracks(playlist)
            } else {
                await playlistManager.loadPlaylistTracks(for: playlist.id)
            }
        }
    }

    /// Reorders one section's playlists; every other playlist keeps its slot.
    /// Resolves live playlists from `playlistManager` by ID so hydrated `.tracks`
    /// arrays are never overwritten by metadata-only snapshots.
    private func handlePlaylistReorder(_ visibleOrder: [Playlist]) {
        let liveByID = Dictionary(
            playlistManager.playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let liveVisibleOrder = visibleOrder.compactMap { liveByID[$0.id] }
        let visibleIDs = Set(liveVisibleOrder.map(\.id))
        var visibleIterator = liveVisibleOrder.makeIterator()
        var merged: [Playlist] = []
        merged.reserveCapacity(playlistManager.playlists.count)
        for playlist in playlistManager.playlists {
            if visibleIDs.contains(playlist.id) {
                if let next = visibleIterator.next() {
                    merged.append(next)
                }
            } else {
                merged.append(playlist)
            }
        }
        while let next = visibleIterator.next() {
            merged.append(next)
        }
        playlistManager.reorderPlaylists(merged)
    }

    // MARK: - Menus

    private func playlistMenuItems(for playlist: Playlist) -> [ContextMenuItem] {
        PlaylistMenuBuilder.items(for: playlist, playlistManager: playlistManager) {
            playlistToDelete = playlist
            showingDeleteConfirmation = true
        }
    }
}
