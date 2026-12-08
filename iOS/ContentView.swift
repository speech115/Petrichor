//
// ContentView (iOS)
//
// iPhone main window: four tabs in one bar — Home, Discover, Playlists,
// Search — the shape Apple Music uses. Search is a plain tab, not a
// `role: .search` one: that role draws a separate round button beside the
// pill, which would leave the bar with three items and a satellite.
//
// The tab bar minimizes on scroll down and the accessory (mini player)
// expands with it. Every tab puts its name in a large title top-left and the
// settings gear top-right.
//

import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

private enum IOSSection: Hashable {
    case home
    case discover
    case playlists
    case search
}

private enum ActivePresentation: Equatable {
    case none
    case settings
    case nowPlaying
    case playlistImporter
    case importSummary(String)
}

struct ContentView: View {
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    @ObservedObject private var playbackAvailability: PlaybackAvailabilityObservation

    @State private var selectedTab: IOSSection = .home
    @State private var homePath: [LibraryDestination] = []
    @State private var activePresentation: ActivePresentation = .none
    /// Incremented every time the Search tab is tapped while Search is already
    /// open. SearchView watches it and raises the keyboard.
    @State private var searchFocusRequest = 0
    @Namespace private var settingsZoomNamespace
    @Namespace private var nowPlayingZoomNamespace

    init(
        libraryManager: LibraryManager,
        playlistManager: PlaylistManager,
        playbackManager: PlaybackManager
    ) {
        self.libraryManager = libraryManager
        self.playlistManager = playlistManager
        self.playbackManager = playbackManager
        playbackAvailability = playbackManager.availabilityObservation
    }

    private var isShowingNowPlaying: Bool {
        activePresentation == .nowPlaying
    }

    private func presentationBinding(for target: ActivePresentation) -> Binding<Bool> {
        Binding(
            get: { activePresentation == target },
            set: { isPresented in
                if isPresented {
                    activePresentation = target
                } else if activePresentation == target {
                    activePresentation = .none
                }
            }
        )
    }

    private var importSummaryMessage: String? {
        if case .importSummary(let message) = activePresentation { return message }
        return nil
    }

    private var isShowingImportSummary: Binding<Bool> {
        Binding(
            get: { importSummaryMessage != nil },
            set: { isPresented in
                if !isPresented, case .importSummary = activePresentation {
                    activePresentation = .none
                }
            }
        )
    }

    var body: some View {
        mainInterface
        .toastHost(isActive: !isShowingNowPlaying)
        .background {
            LibraryPreparation(playlistManager: playlistManager, playlistMetadata: playlistManager.metadataObservation)
            MergeSheetHost(libraryManager: libraryManager)
        }
        .environment(\.settingsZoomNamespace, settingsZoomNamespace)
        .sheet(isPresented: presentationBinding(for: .settings)) {
            NavigationStack {
                SettingsScreen()
            }
            .settingsZoomDestination()
            .environment(\.settingsZoomNamespace, settingsZoomNamespace)
        }
        // Mini-player artwork zooms into the full player (Music-style). The
        // earlier slide overlay was faster (~120 vs ~212 ms) but never read as
        // the Music morph; system zoom wins on feel. The cover is a modal
        // fullScreenCover, so the system already keeps the covered TabView out
        // of hit-testing and VoiceOver — no manual gating needed (the old
        // overlay had to do it by hand).
        .fullScreenCover(isPresented: presentationBinding(for: .nowPlaying)) {
            NowPlayingScreen(
                isPresented: presentationBinding(for: .nowPlaying),
                playbackManager: playbackManager,
                playlistManager: playlistManager
            )
            .navigationTransition(.zoom(sourceID: NowPlayingZoomID.player, in: nowPlayingZoomNamespace))
        }
        // The CI benchmark's "Open Now Playing" interval starts here, whatever
        // asked for the player (tap or swipe); NowPlayingScreen ends it.
        .onChange(of: isShowingNowPlaying) { _, isShowing in
            if isShowing { PerfSignposts.beginOpenNowPlaying() }
        }
        .trackActionSheets(isActive: !isShowingNowPlaying, playlistManager: playlistManager)
        .fileImporter(
            isPresented: presentationBinding(for: .playlistImporter),
            allowedContentTypes: ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) },
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task {
                    let importResult = await playlistManager.importPlaylists(from: urls)
                    await MainActor.run {
                        activePresentation = .importSummary(Self.importSummary(for: importResult))
                    }
                }
            }
        }
        .alert(
            String(localized: "Import Playlists"),
            isPresented: isShowingImportSummary
        ) {
            Button(String(localized: "OK"), role: .cancel) {
                activePresentation = .none
            }
        } message: {
            Text(importSummaryMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .goToLibraryFilter)) { notification in
            if let filterType = notification.userInfo?["filterType"] as? LibraryFilterType,
               let filterValue = notification.userInfo?["filterValue"] as? String {
                let items = libraryManager.getLibraryFilterItems(for: filterType)
                guard let item = items.first(where: { $0.name == filterValue }) else { return }
                if isShowingNowPlaying { activePresentation = .none }
                selectedTab = .home
                homePath = [LibraryNavigation.destination(for: filterType, item: item, libraryManager: libraryManager)]
            }
        }
        // A tap on a system-search result (CoreSpotlight). The identifier is
        // routed exactly like `.goToLibraryFilter`: home tab, one pushed
        // destination. A track result opens its album page - no autoplay.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                  let destination = SpotlightRouter.destination(for: identifier, libraryManager: libraryManager) else {
                return
            }
            selectedTab = .home
            homePath = [destination]
        }

    }

    private var mainInterface: some View {
        TabView(selection: tabSelection) {
            Tab(value: IOSSection.home) {
                homeTab
            } label: {
                Label {
                    Text(String(localized: "Home"))
                } icon: {
                    SymbolImage(Icons.musicNoteHouse)
                }
            }
            Tab(value: IOSSection.discover) {
                discoverTab
            } label: {
                Label {
                    Text(String(localized: "Discover"))
                } icon: {
                    SymbolImage(Icons.sparkles)
                }
            }
            Tab(value: IOSSection.playlists) {
                playlistsTab
            } label: {
                Label {
                    Text(String(localized: "Playlists"))
                } icon: {
                    SymbolImage(Icons.musicNoteList)
                }
            }
            Tab(value: IOSSection.search) {
                searchTab
            } label: {
                Label {
                    Text(String(localized: "Search"))
                } icon: {
                    SymbolImage(Icons.magnifyingGlass)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: playbackAvailability.hasCurrentTrack) {
            // Never hidden while the player is up. The full surface is opaque
            // and covers it anyway; hiding it meant a drag revealed an empty
            // accessory and the artwork and title snapped in at unmount.
            MiniPlayerAccessory(
                playbackManager: playbackManager,
                playlistManager: playlistManager,
                showingNowPlaying: presentationBinding(for: .nowPlaying),
                zoomNamespace: nowPlayingZoomNamespace
            )
        }
        .environment(\.playerSurfaceCoversContent, isShowingNowPlaying)
    }

    /// Tapping the tab you are already on still runs the selection setter,
    /// which is the only place a re-tap can be observed.
    private var tabSelection: Binding<IOSSection> {
        Binding(
            get: { selectedTab },
            set: { tab in
                if tab == .search, selectedTab == .search {
                    searchFocusRequest += 1
                }
                if tab != selectedTab {
                    PerfSignposts.beginSwitchTab()
                }
                selectedTab = tab
            }
        )
    }

    // MARK: - Home Tab

    private var homeTab: some View {
        HomeTabView(
            playlistManager: playlistManager,
            playbackManager: playbackManager,
            path: $homePath,
            showingSettings: presentationBinding(for: .settings)
        )
    }

    // MARK: - Discover Tab

    private var discoverTab: some View {
        DiscoverTabView(
            playlistManager: playlistManager,
            playbackManager: playbackManager,
            showingSettings: presentationBinding(for: .settings)
        )
    }

    // MARK: - Playlists Tab

    private var playlistsTab: some View {
        PlaylistsTabView(
            playlistManager: playlistManager,
            playbackManager: playbackManager,
            showingPlaylistImporter: presentationBinding(for: .playlistImporter),
            showingSettings: presentationBinding(for: .settings)
        )
    }

    // MARK: - Search Tab

    private var searchTab: some View {
        SearchView(
            playlistManager: playlistManager,
            playbackManager: playbackManager,
            showingSettings: presentationBinding(for: .settings),
            focusRequest: searchFocusRequest
        )
    }

    // MARK: - Import Summary

    /// One-line digest of a playlist import, mirroring the macOS notification.
    private static func importSummary(for result: BulkImportResult) -> String {
        var parts: [String] = []

        if result.successful > 0 {
            parts.append(String(
                localized: "Successfully imported \(result.successful) playlists (\(result.totalTracksImported) tracks)"
            ))
        }

        if result.withWarnings > 0 {
            parts.append(String(
                localized: "Imported \(result.withWarnings) playlists with \(result.totalTracksMissing) missing tracks"
            ))
        }

        if result.failed > 0 {
            parts.append(String(localized: "Failed to import \(result.failed) playlists"))
        }

        return parts.joined(separator: "\n")
    }
}

/// Warms list snapshots and playlist covers in the background. A separate
/// view so the catalog and cache publishers redraw only this, not the tab
/// hierarchy: every played track republishes the smart playlists, and
/// redrawing the root that often swallowed the mini-player tap.
private struct LibraryPreparation: View {
    @EnvironmentObject var libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    @ObservedObject var playlistMetadata: PlaylistMetadataObservation
    @ObservedObject private var screenCache = LibraryScreenCache.shared

    var body: some View {
        Color.clear
            .onReceive(NotificationCenter.default.publisher(for: .trackFavoriteStatusChanged)) { _ in
                screenCache.invalidateTrackLists()
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackPlaybackHistoryChanged)) { _ in
                screenCache.invalidateHomeFeed()
            }
            .task(id: "\(libraryManager.libraryRevision)-\(libraryManager.entitiesLoaded)-"
                + "\(libraryManager.launchWorkStarted)-\(screenCache.trackRevision)") {
                // Warming whole-library lists waits for launch preparation to finish.
                guard libraryManager.entitiesLoaded, libraryManager.launchWorkStarted else { return }
                await screenCache.prepareDiscover(libraryManager)
                if let favorites = playlistManager.playlists.first(where: { $0.name == DefaultPlaylists.favorites }) {
                    await LibraryScreenCache.shared.preparePlaylist(favorites, library: libraryManager, manager: playlistManager)
                }
                await screenCache.warmTopPlaylists(
                    playlistMetadata.playlists,
                    library: libraryManager,
                    manager: playlistManager
                )
                await LibraryScreenCache.shared.prepareLibrary(libraryManager)
            }
            .task(id: LibraryScreenCache.playlistPreviewIdentity(
                playlistMetadata.playlists,
                revision: libraryManager.libraryRevision,
                trackRevision: screenCache.trackRevision
            )) {
                await screenCache.preparePlaylistPreviews(playlistMetadata.playlists, library: libraryManager)
            }
    }
}

/// Hosts the rare merge sheet so observing `LibraryManager` stays outside
/// `ContentView` and never rebuilds the four tabs on scan/entity publications.
private struct MergeSheetHost: View {
    @ObservedObject var libraryManager: LibraryManager

    var body: some View {
        Color.clear
            .sheet(item: $libraryManager.pendingMergeRequest) { request in
                NavigationStack {
                    MergeEntitySheet(request: request)
                        .environmentObject(libraryManager)
                }
            }
    }
}
