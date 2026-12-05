import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    @Binding var selectedFilterType: LibraryFilterType
    @Binding var selectedFilterItem: LibraryFilterItem?
    @Binding var pendingSelection: LibraryFilterRequest?
    @Binding var cachedFilteredTracks: [Track]

    @AppStorage("trackTableRowSize")
    private var trackTableRowSize: TableRowSize = .expanded

    @State private var selectedTrackID: String?
    @State private var isLibrarySearchActive = false
    @State private var isViewReady = false
    @State private var trackTableSortOrder = [KeyPathComparator(\Track.title)]
    @State private var filterUpdateTask: Task<Void, Never>?
    @State private var lastFilterUpdateAt: Date = .distantPast
    @Binding var pendingFilter: LibraryFilterRequest?
    /// The list column's find field and sort order, shown in the toolbar as
    /// the Music app's "Find in Artists".
    @Binding var listSearchText: String
    @Binding var listSortAscending: Bool

    var body: some View {
        if !libraryManager.shouldShowMainUI {
            NoMusicEmptyStateView(context: .mainWindow)
        } else {
            tracksListView
                .onAppear {
                    processPendingFilter()
                    if cachedFilteredTracks.isEmpty, selectedFilterItem != nil {
                        updateFilteredTracks()
                    }
                }
                .onDisappear {
                    isViewReady = false
                }
                .onChange(of: libraryManager.libraryRevision) { _, _ in
                    if let currentItem = selectedFilterItem, currentItem.isAllItem {
                        selectedFilterItem = LibraryFilterItem.allItem(
                            for: selectedFilterType,
                            totalCount: libraryManager.tracks.count
                        )
                    }
                }
                .onChange(of: selectedFilterItem) {
                    updateFilteredTracks()
                }
                .onChange(of: selectedFilterType) {
                    updateFilteredTracks()
                }
                .onChange(of: libraryManager.totalTrackCount) {
                    updateFilteredTracks()
                }
                .onChange(of: pendingFilter) {
                    processPendingFilter()
                }
                .onChange(of: libraryManager.globalSearchText) {
                    handleGlobalSearch()
                }
                .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
                    updateFilteredTracks()
                }
        }
    }

    // MARK: - Helper Methods

    private func processPendingFilter() {
        guard let request = pendingFilter else { return }

        pendingFilter = nil
        selectedFilterType = request.filterType
        pendingSelection = request
    }

    private func handleGlobalSearch() {
        isLibrarySearchActive = true
        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            await MainActor.run {
                updateFilteredTracks()
                isLibrarySearchActive = false
            }
        }
    }

    init(
        selectedFilterType: Binding<LibraryFilterType>,
        selectedFilterItem: Binding<LibraryFilterItem?>,
        pendingSelection: Binding<LibraryFilterRequest?>,
        cachedFilteredTracks: Binding<[Track]>,
        pendingFilter: Binding<LibraryFilterRequest?> = .constant(nil),
        listSearchText: Binding<String> = .constant(""),
        listSortAscending: Binding<Bool> = .constant(true)
    ) {
        self._selectedFilterType = selectedFilterType
        self._selectedFilterItem = selectedFilterItem
        self._pendingSelection = pendingSelection
        self._cachedFilteredTracks = cachedFilteredTracks
        self._pendingFilter = pendingFilter
        self._listSearchText = listSearchText
        self._listSortAscending = listSortAscending
    }

    // MARK: - Tracks List View

    private var visibleTracks: [Track] {
        cachedFilteredTracks
    }

    private var tracksListView: some View {
        GeometryReader { geometry in
            let tracks = visibleTracks
            if !tracks.isEmpty {
                TrackView(
                    tracks: tracks,
                    selectedTrackID: $selectedTrackID,
                    playlistID: nil,
                    entityID: selectedFilterItem?.id,
                    sortOrder: $trackTableSortOrder,
                    onPlayTrack: { track in
                        playlistManager.playTrack(track, fromTracks: cachedFilteredTracks)
                        playlistManager.currentQueueSource = .library
                    },
                    contextMenuItems: { track, _ in
                        TrackContextMenu.createMenuItems(
                            for: track,
                            playlistManager: playlistManager,
                            currentContext: .library
                        )
                    },
                    pageHeader: AnyView(libraryPageHeader),
                    topSafeArea: geometry.safeAreaInsets.top
                )
                .ignoresSafeArea(.container, edges: .top)
            } else if isAwaitingArtist {
                Text("Select an Artist")
                    .font(.system(size: 20, weight: .bold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    libraryPageHeader
                    if !isLibrarySearchActive {
                        emptyFilterView
                    }
                }
            }
        }
        .toolbar {
            // The list's title, as the Music app's "Artists" over its column.
            ToolbarItem(placement: .navigation) {
                Text(selectedFilterType.pluralDisplayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .navigation) {
                listMenu
            }
            ToolbarItem(placement: .automatic) {
                TrackTableOptionsDropdown(
                    sortOrder: $trackTableSortOrder,
                    tableRowSize: $trackTableRowSize,
                    isToolbarItem: true
                )
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .automatic) {
                SearchInputField(
                    text: $listSearchText,
                    placeholder: String(localized: "Find in “\(selectedFilterType.pluralDisplayName)”"),
                    fontSize: 13,
                    controlSize: .large
                )
                .frame(width: 327)
            }
        }
    }

    /// What the list shows (artists, genres, years…) and its order.
    private var listMenu: some View {
        Menu {
            Picker(selection: $selectedFilterType) {
                ForEach(LibraryFilterType.allCases, id: \.self) { type in
                    Label(type.pluralDisplayName, systemImage: type.icon).tag(type)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
            Picker("Sort order", selection: $listSortAscending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort by", systemImage: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .help("Sort by")
    }

    private var libraryPageHeader: some View {
        PlaylistHeader {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(headerTitle)
                        .font(DetailPageStyle.titleFont)
                        .lineLimit(2)

                    Text(String(localized: "\(cachedFilteredTracks.count) songs"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                PlayShuffleButtons(
                    onPlay: { playFiltered(shuffle: false) },
                    onShuffle: { playFiltered(shuffle: true) },
                    isDisabled: cachedFilteredTracks.isEmpty
                )
            }
        }
    }

    private func playFiltered(shuffle: Bool) {
        let tracks = cachedFilteredTracks
        guard !tracks.isEmpty else { return }
        if playlistManager.isShuffleEnabled != shuffle {
            playlistManager.toggleShuffle()
        }
        let startTrack = shuffle ? (tracks.randomElement() ?? tracks[0]) : tracks[0]
        playlistManager.playTrack(startTrack, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }

    /// Artists opens with nothing picked, as in the Music app.
    private var isAwaitingArtist: Bool {
        selectedFilterType == .artists && selectedFilterItem == nil
            && libraryManager.globalSearchText.isEmpty
    }

    // MARK: - Tracks List Header

    private var headerTitle: String {
        if !libraryManager.globalSearchText.isEmpty {
            return String(localized: "Search Results")
        } else if let filterItem = selectedFilterItem {
            if filterItem.isAllItem {
                return String(localized: "All Tracks")
            } else {
                return filterItem.name
            }
        } else {
            return String(localized: "All Tracks")
        }
    }

    // MARK: - Empty Filter View

    private var emptyFilterView: some View {
        VStack(spacing: 16) {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 48))
                .foregroundColor(.gray)

            (libraryManager.globalSearchText.isEmpty ? Text("No Tracks Found") : Text("No Search Results"))
                .font(.headline)

            if !libraryManager.globalSearchText.isEmpty {
                Text("No tracks found matching \"\(libraryManager.globalSearchText)\"")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else if let filterItem = selectedFilterItem, !filterItem.isAllItem {
                Text("No tracks found for \"\(filterItem.name)\"")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("No tracks match the current filter")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - Filtering Tracks Helper

    private func updateFilteredTracks() {
        let now = Date()
        // Only debounce when the previous request was very recent (rapid sidebar
        // navigation). A single deliberate selection should load immediately.
        let isRapidChange = now.timeIntervalSince(lastFilterUpdateAt) < 0.1
        lastFilterUpdateAt = now

        filterUpdateTask?.cancel()

        if !libraryManager.globalSearchText.isEmpty {
            var tracks = libraryManager.searchResults

            if let filterItem = selectedFilterItem, !filterItem.isAllItem {
                tracks = tracks.filter { track in
                    selectedFilterType.trackMatches(track, filterValue: filterItem.name)
                }
            }

            cachedFilteredTracks = tracks
        } else {
            if let filterItem = selectedFilterItem {
                if filterItem.isAllItem {
                    cachedFilteredTracks = []
                } else {
                    let filterType = selectedFilterType
                    let filterValue = filterItem.name
                    let albumId = filterItem.albumId
                    let libManager = libraryManager

                    filterUpdateTask = Task {
                        if isRapidChange {
                            try? await Task.sleep(nanoseconds: TimeConstants.oneHundredMilliseconds)
                        }

                        guard !Task.isCancelled else { return }

                        let tracks = await Task.detached {
                            libManager.getTracksBy(filterType: filterType, value: filterValue, albumId: albumId)
                        }.value

                        guard !Task.isCancelled else { return }

                        await MainActor.run {
                            self.cachedFilteredTracks = tracks
                        }
                    }
                }
            } else {
                cachedFilteredTracks = []
            }
        }
    }
}

#Preview {
    @Previewable @State var filterType: LibraryFilterType = .artists
    @Previewable @State var filterItem: LibraryFilterItem?
    @Previewable @State var pendingSelection: LibraryFilterRequest?
    @Previewable @State var cachedTracks: [Track] = []

    LibraryView(
        selectedFilterType: $filterType,
        selectedFilterItem: $filterItem,
        pendingSelection: $pendingSelection,
        cachedFilteredTracks: $cachedTracks
    )
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playbackManager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.libraryManager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playlistManager
        }())
}
