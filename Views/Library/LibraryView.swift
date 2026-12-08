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
    @State var isLibrarySearchActive = false
    @State private var isViewReady = false
    @State private var trackTableSortOrder = [KeyPathComparator(\Track.title)]
    @State var filterUpdateTask: Task<Void, Never>?
    @State var lastFilterUpdateAt: Date = .distantPast
    @Binding var pendingFilter: LibraryFilterRequest?
    /// The list column's find field and sort order, shown in the toolbar as
    /// the Music app's "Find in Artists".
    @Binding var listSearchText: String
    @Binding var listSortAscending: Bool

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

    // MARK: - Tracks List View

    private var visibleTracks: [Track] {
        cachedFilteredTracks
    }

    private var tracksListView: some View {
        Group {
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
                    pageHeader: AnyView(libraryPageHeader)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    /// Artists opens with nothing picked, as in the Music app.
    private var isAwaitingArtist: Bool {
        selectedFilterType == .artists && selectedFilterItem == nil
            && libraryManager.globalSearchText.isEmpty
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
