import SwiftUI

/// The Discover rotation: library tracks not played yet, styled as an Apple Music
/// playlist page with whole-page scrolling and native toolbar controls.
struct DiscoverView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    /// Only attach toolbar and search field while Discover is the active section.
    var isActive = true

    @AppStorage("trackTableRowSize")
    private var trackTableRowSize: TableRowSize = .expanded

    @State private var selectedTrackID: String?
    @State private var trackTableSortOrder = [KeyPathComparator(\Track.title)]
    @State private var searchText = ""

    private var visibleTracks: [Track] {
        PlaylistFind.filter(libraryManager.discoverTracks, query: searchText)
    }

    var body: some View {
        GeometryReader { geometry in
            let filtered = visibleTracks
            if !filtered.isEmpty {
                TrackView(
                    tracks: filtered,
                    selectedTrackID: $selectedTrackID,
                    playlistID: nil,
                    entityID: nil,
                    sortOrder: $trackTableSortOrder,
                    onPlayTrack: { track in
                        playlistManager.playTrack(track, fromTracks: libraryManager.discoverTracks)
                        playlistManager.currentQueueSource = .library
                    },
                    contextMenuItems: { track, _ in
                        TrackContextMenu.createMenuItems(
                            for: track,
                            playlistManager: playlistManager,
                            currentContext: .library
                        )
                    },
                    pageHeader: AnyView(discoverHeader),
                    topSafeArea: geometry.safeAreaInsets.top
                )
                .id(libraryManager.discoverLastUpdated)
                .ignoresSafeArea(.container, edges: .top)
            } else {
                VStack(spacing: 0) {
                    discoverHeader
                    if !libraryManager.discoverTracks.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            String(localized: "No undiscovered tracks"),
                            systemImage: Icons.sparkles,
                            description: Text("You've played all tracks in your library!")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .if(isActive) { view in
            view.toolbar { discoverToolbar }
        }
        .onAppear {
            if libraryManager.discoverTracks.isEmpty {
                Task { await libraryManager.loadDiscoverTracks() }
            }
        }
    }

    // MARK: - Header & Toolbar

    private var discoverHeader: some View {
        PlaylistHeader {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Discover")
                        .font(DetailPageStyle.titleFont)

                    Text(String(localized: "\(libraryManager.discoverTracks.count) songs"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                PlayShuffleButtons(
                    onPlay: { playDiscover(shuffle: false) },
                    onShuffle: { playDiscover(shuffle: true) },
                    isDisabled: libraryManager.discoverTracks.isEmpty
                )
            }
        }
    }

    @ToolbarContentBuilder private var discoverToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Button {
                Task { await libraryManager.refreshDiscoverTracks() }
            } label: {
                Label("Refresh Discover tracks", systemImage: "arrow.clockwise")
            }
            .help("Refresh Discover tracks")

            TrackTableOptionsDropdown(
                sortOrder: $trackTableSortOrder,
                tableRowSize: $trackTableRowSize,
                isToolbarItem: true
            )
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }
        ToolbarItem(placement: .automatic) {
            SearchInputField(
                text: $searchText,
                placeholder: String(localized: "Find in Discover"),
                fontSize: 13,
                controlSize: .regular
            )
            .frame(width: 240)
        }
    }

    private func playDiscover(shuffle: Bool) {
        let tracks = libraryManager.discoverTracks
        guard !tracks.isEmpty else { return }
        if playlistManager.isShuffleEnabled != shuffle {
            playlistManager.toggleShuffle()
        }
        let startTrack = shuffle ? (tracks.randomElement() ?? tracks[0]) : tracks[0]
        playlistManager.playTrack(startTrack, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }
}
