import SwiftUI
import UniformTypeIdentifiers

enum RightSidebarContent: Equatable {
    case none
    case queue
    case trackDetail(Track)
    case lyrics
}

private enum MainWindowPanelState: String {
    case none
    case queue
    case lyrics

    init(content: RightSidebarContent) {
        switch content {
        case .queue:
            self = .queue
        case .lyrics:
            self = .lyrics
        case .none, .trackDetail:
            self = .none
        }
    }

    var content: RightSidebarContent {
        switch self {
        case .none:
            return .none
        case .queue:
            return .queue
        case .lyrics:
            return .lyrics
        }
    }
}

private let mainWindowPanelStateKey = "mainWindowPanelState"

struct ContentView: View {
    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true
    @AppStorage("tintNowPlayingBackground")
    private var tintNowPlayingBackground = true
    @Environment(\.colorScheme)
    private var colorScheme

    @State private var selectedTab: Sections = .home
    @State private var showingSettings = false
    @AppStorage(mainWindowPanelStateKey)
    private var mainWindowPanelState: MainWindowPanelState = .none
    @State private var rightSidebarContent: RightSidebarContent = .none
    @State private var isImmersiveActive = false
    // Toolbar state captured before immersive hides it, so closing restores it.
    /// The toolbar's visibility before immersive hid it; nil once it is restored.
    /// A reopen while the restore is pending keeps it, not the hidden state.
    @State private var immersiveToolbarWasVisible: Bool?
    @State private var pendingLibraryFilter: LibraryFilterRequest?
    /// An album or artist page shown over the current section, with a back button.
    @State private var detailEntity: (any Entity)?
    @State private var windowDelegate = WindowDelegate()
    @State private var shouldFocusSearch = false
    @State private var showingExportPlaylistSheet = false
    @State private var showingQueueHistory = false

    // Sidebar selection state (owned here, passed as bindings to sidebars + content views)
    @State private var selectedPlaylist: Playlist?
    @AppStorage("librarySelectedFilterType")
    private var libraryFilterType: LibraryFilterType = .artists
    @State private var libraryFilterItem: LibraryFilterItem?
    @State private var libraryPendingSelection: LibraryFilterRequest?
    @State private var libraryFilteredItems: [LibraryFilterItem] = []
    @State private var libraryCachedTracks: [Track] = []
    @State private var librarySelectedSidebarItem: LibrarySidebarItem?
    @State private var libraryListSearch = ""
    @State private var libraryListAscending = true

    init() {
        let raw = UserDefaults.standard.string(forKey: mainWindowPanelStateKey)
        let restoredPanel = MainWindowPanelState(rawValue: raw ?? "") ?? .none
        _rightSidebarContent = State(initialValue: restoredPanel.content)
    }

    var body: some View {
        // No divider under the title bar, as in the Music app: the sidebar's
        // material runs up to the window's top edge around the window buttons.
        mainContentArea
        // Queue, lyrics and track info open as the window's inspector, as the
        // Music app's queue: a full-height column on the right, and the
        // content with its toolbar items narrows to make room for it.
        .inspector(isPresented: isSidePanelPresented) {
            sidePanel
                .inspectorColumnWidth(min: 258, ideal: 258, max: 420)
                .toolbar {
                    inspectorToolbar
                }
        }
        .onKeyPress(.space) {
            if isCurrentlyEditingText() {
                return .ignored
            }

            if playbackManager.currentTrack != nil {
                DispatchQueue.main.async {
                    playbackManager.togglePlayPause()
                }
                return .handled
            }

            return .ignored
        }
        .frame(minWidth: 1000, minHeight: 600)
        .overlay {
            if isImmersiveActive {
                ImmersiveView(
                    isPresented: $isImmersiveActive,
                    artwork: NowPlayingArtwork.image(for: playbackManager.nowPlayingArtwork.shown),
                    gradient: NowPlayingArtwork.gradient(
                        for: playbackManager.currentTrack,
                        isDark: colorScheme == .dark,
                        enabled: useArtworkColors && tintNowPlayingBackground
                    ),
                    trackID: playbackManager.nowPlayingArtwork.shown?.trackID,
                    isDarkMode: colorScheme == .dark
                )
                .transition(.move(edge: .bottom))
            }
        }
        .onChange(of: isImmersiveActive) { _, active in
            guard !active else { return }

            DispatchQueue.main.asyncAfter(deadline: .now() + AnimationDuration.immersiveTransition) {
                guard !isImmersiveActive, let wasVisible = immersiveToolbarWasVisible else { return }
                WindowManager.shared.mainWindow?.toolbar?.isVisible = wasVisible
                immersiveToolbarWasVisible = nil
            }
        }
        .onAppear(perform: handleOnAppear)
        #if DEBUG
        // Parity measurements open straight on a page: `-parityPlaylist "<name>"`.
        .onChange(of: playlistManager.playlists.count, initial: true) {
            guard selectedPlaylist == nil,
                  let name = UserDefaults.standard.string(forKey: "parityPlaylist"),
                  let playlist = playlistManager.playlists.first(where: { $0.name == name })
            else { return }
            selectedPlaylist = playlist
            selectedTab = .playlists
        }
        #endif
        .contentViewNotificationHandlers(
            shouldFocusSearch: $shouldFocusSearch,
            showingSettings: $showingSettings,
            selectedTab: $selectedTab,
            goToLibraryFilter: goToLibraryFilter,
            showTrackDetail: showTrackDetail
        )
        .onChange(of: playbackManager.currentTrack?.id) { oldId, _ in
            if case .trackDetail(let currentDetailTrack) = rightSidebarContent,
               currentDetailTrack.id == oldId,
               let newTrack = playbackManager.currentTrack {
                rightSidebarContent = .trackDetail(newTrack)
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
        .onChange(of: rightSidebarContent) { _, newValue in
            mainWindowPanelState = MainWindowPanelState(content: newValue)
        }
        .onChange(of: libraryManager.globalSearchText) { _, newValue in
            if !newValue.isEmpty {
                detailEntity = nil
            }
        }
        .background(WindowAccessor(windowDelegate: windowDelegate))
        .navigationTitle("")
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .environmentObject(libraryManager)
        }
        .sheet(isPresented: $playlistManager.showingCreatePlaylistModal) {
            CreatePlaylistSheet(
                isPresented: $playlistManager.showingCreatePlaylistModal,
                playlistName: $playlistManager.newPlaylistName,
                tracksToAdd: playlistManager.tracksToAddToNewPlaylist
            ) {
                playlistManager.createPlaylistFromModal()
            }
            .environmentObject(playlistManager)
        }
        .sheet(isPresented: $playlistManager.showingSmartPlaylistEditor) {
            SmartPlaylistEditorSheet(
                isPresented: $playlistManager.showingSmartPlaylistEditor,
                editingPlaylist: playlistManager.smartPlaylistToEdit
            )
            .environmentObject(playlistManager)
        }
        .sheet(isPresented: $playlistManager.showingRegularPlaylistEditor) {
            RegularPlaylistEditorSheet(
                isPresented: $playlistManager.showingRegularPlaylistEditor,
                editingPlaylist: playlistManager.regularPlaylistToEdit
            )
            .environmentObject(libraryManager)
            .environmentObject(playlistManager)
        }
        .sheet(isPresented: $showingExportPlaylistSheet) {
            ExportPlaylistsSheet(isPresented: $showingExportPlaylistSheet)
                .environmentObject(playlistManager)
        }
        .sheet(item: $libraryManager.pendingMergeRequest) { request in
            MergeEntitySheet(request: request)
                .environmentObject(libraryManager)
        }
        .onReceive(NotificationCenter.default.publisher(for: .importPlaylists)) { _ in
            importPlaylists()
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportPlaylists)) { _ in
            showingExportPlaylistSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleSidePanel)) { notification in
            guard let panel = notification.object as? RightSidebarContent else { return }
            rightSidebarContent = rightSidebarContent == panel ? .none : panel
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleImmersivePlayer)) { _ in
            guard playbackManager.currentTrack != nil || isImmersiveActive else { return }
            if isImmersiveActive {
                withAnimation(.easeInOut(duration: AnimationDuration.immersiveTransition)) {
                    isImmersiveActive = false
                }
            } else {
                openImmersive()
            }
        }
    }

    /// Opens immersive mode, hiding the toolbar only once the cover animation finishes
    /// so its reflow stays hidden behind immersive (hiding earlier reveals a jump).
    private func openImmersive() {
        if immersiveToolbarWasVisible == nil {
            immersiveToolbarWasVisible = WindowManager.shared.mainWindow?.toolbar?.isVisible ?? true
        }
        withAnimation(.easeInOut(duration: AnimationDuration.immersiveTransition)) {
            isImmersiveActive = true
        }
        // Hide the toolbar after the cover animation via a timed dispatch rather than
        // withAnimation's completion handler, which fires unreliably on macOS 14.
        DispatchQueue.main.asyncAfter(deadline: .now() + AnimationDuration.immersiveTransition) {
            if isImmersiveActive {
                WindowManager.shared.mainWindow?.toolbar?.isVisible = false
            }
        }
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
                    .navigationSplitViewColumnWidth(
                        min: 200,
                        ideal: 200,
                        max: 320
                    )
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
            selectedTab: $selectedTab,
            selectedPlaylist: $selectedPlaylist,
            isShowingPage: detailEntity != nil
        ) {
            detailEntity = nil
        }
    }

    private var sectionContent: some View {
        ZStack {
            // Kept alive while hidden: rebuilding the Discover table is slow.
            let isDiscoverActive = selectedTab == .discover && detailEntity == nil
            DiscoverView(isActive: isDiscoverActive)
                .opacity(isDiscoverActive ? 1 : 0)
                .allowsHitTesting(isDiscoverActive)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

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
                            selectedFilterItem: $libraryFilterItem,
                            pendingSelection: $libraryPendingSelection,
                            filteredItems: $libraryFilteredItems,
                            selectedSidebarItem: $librarySelectedSidebarItem,
                            searchText: $libraryListSearch,
                            sortAscending: $libraryListAscending
                        )
                        // The Music app's artist column is 300 pt.
                        .frame(width: 300)

                        LibraryView(
                            selectedFilterType: $libraryFilterType,
                            selectedFilterItem: $libraryFilterItem,
                            pendingSelection: $libraryPendingSelection,
                            cachedFilteredTracks: $libraryCachedTracks,
                            pendingFilter: $pendingLibraryFilter,
                            listSearchText: $libraryListSearch,
                            listSortAscending: $libraryListAscending
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                case .playlists:
                    PlaylistsView(selectedPlaylist: $selectedPlaylist)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .search:
                    SearchPage(shouldFocusField: shouldFocusSearch) { detailEntity = $0 }

                case .discover:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isSidePanelPresented: Binding<Bool> {
        Binding(
            get: { rightSidebarContent != .none },
            set: { if !$0 { rightSidebarContent = .none } }
        )
    }

    @ViewBuilder private var sidePanel: some View {
        switch rightSidebarContent {
        case .queue:
            PlayQueueView(showingHistory: $showingQueueHistory)
        case .trackDetail(let track):
            TrackDetailView(track: track) {
                rightSidebarContent = .none
            }
        case .lyrics:
            TrackLyricsView()
        case .none:
            EmptyView()
        }
    }

    /// Context-aware inspector toolbar: Queue shows History, Shuffle and Repeat;
    /// Track Info shows a native Close button; Lyrics stays uncluttered as in Music.
    @ToolbarContentBuilder private var inspectorToolbar: some ToolbarContent {
        switch rightSidebarContent {
        case .queue:
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingQueueHistory.toggle()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .tint(showingQueueHistory ? .accentColor : nil)
                .help(showingQueueHistory ? String(localized: "Playing Next") : String(localized: "History"))

                Button {
                    playlistManager.toggleShuffle()
                } label: {
                    Label("Shuffle", systemImage: Icons.shuffleFill)
                }
                .tint(playlistManager.isShuffleEnabled ? .accentColor : nil)
                .help(playlistManager.isShuffleEnabled ? String(localized: "Disable Shuffle") : String(localized: "Enable Shuffle"))

                Button {
                    playlistManager.toggleRepeatMode()
                } label: {
                    Label("Repeat", systemImage: Icons.repeatIcon(for: playlistManager.repeatMode))
                }
                .tint(playlistManager.repeatMode != .off ? .accentColor : nil)
                .help(playlistManager.repeatMode.tooltip)
            }
        case .trackDetail:
            ToolbarItem(placement: .primaryAction) {
                Button {
                    rightSidebarContent = .none
                } label: {
                    Label("Close", systemImage: "xmark")
                }
                .help("Close")
            }
        case .lyrics, .none:
            ToolbarItem(placement: .primaryAction) {
                EmptyView()
            }
        }
    }

    private var playerCapsule: some View {
        PlayerView(rightSidebarContent: $rightSidebarContent)
            .padding(.horizontal, 16)
            .padding(.bottom, PlayerView.bottomMargin)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Event Handlers

    private func handleOnAppear() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    // MARK: - Playlist Import/Export

    private func importPlaylists() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Playlists")
        panel.message = String(localized: "Select up to 25 playlist files to import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }

        panel.begin { response in
            guard response == .OK else { return }

            let urls = panel.urls

            guard urls.count <= 25 else {
                NotificationManager.shared.addMessage(
                    .warning,
                    String(localized: "Selected \(urls.count) files. Please select up to 25 files at a time.")
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    importPlaylists()
                }
                return
            }

            guard !urls.isEmpty else { return }

            NotificationManager.shared.startActivity(String(localized: "Importing playlists..."))

            Task {
                let importResult = await playlistManager.importPlaylists(from: urls)

                await MainActor.run {
                    NotificationManager.shared.stopActivity()
                    showImportNotifications(result: importResult)
                }
            }
        }
    }

    private func showImportNotifications(result: BulkImportResult) {
        var notifications: [(type: NotificationType, message: String)] = []

        // Add individual error messages for failed imports
        for importResult in result.results where importResult.error != nil {
            if let error = importResult.error {
                notifications.append((.error, error.localizedDescription))
            }
        }

        // Build aggregate notification messages
        if result.withWarnings > 0 {
            let message = String(
                localized: "Imported \(result.withWarnings) playlists with \(result.totalTracksMissing) missing tracks"
            )
            notifications.append((.warning, message))
        }

        if result.successful > 0 {
            let message = String(localized: "Successfully imported \(result.successful) playlists (\(result.totalTracksImported) tracks)")
            notifications.append((.info, message))
        }

        if result.totalFiles > 0 && result.successful == 0 && result.withWarnings == 0 {
            let message = String(localized: "Failed to import all \(result.totalFiles) playlists")
            notifications.append((.error, message))
        }

        // Show all notifications
        for notification in notifications {
            NotificationManager.shared.addMessage(notification.type, notification.message)
        }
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
            pendingLibraryFilter = LibraryFilterRequest(filterType: filterType, value: value, albumId: albumId)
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

    private func showTrackDetail(for track: Track) {
        rightSidebarContent = .trackDetail(track)
    }

    private func isCurrentlyEditingText() -> Bool {
        guard let firstResponder = NSApp.keyWindow?.firstResponder else {
            return false
        }

        if firstResponder is NSText || firstResponder is NSTextView {
            return true
        }

        if let textField = firstResponder as? NSTextField, textField.isEditable {
            return true
        }

        return false
    }
}

extension View {
    func contentViewNotificationHandlers(
        shouldFocusSearch: Binding<Bool>,
        showingSettings: Binding<Bool>,
        selectedTab: Binding<Sections>,
        goToLibraryFilter: @escaping (LibraryFilterType, String, Int64?) -> Void,
        showTrackDetail: @escaping (Track) -> Void
    ) -> some View {
        self
            .onReceive(NotificationCenter.default.publisher(for: .focusSearchField)) { _ in
                // Search is a sidebar section, as in the Music app: ⌥⌘F opens it
                // and puts the cursor in its field.
                selectedTab.wrappedValue = .search
                shouldFocusSearch.wrappedValue = false
                DispatchQueue.main.async {
                    shouldFocusSearch.wrappedValue = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .goToLibraryFilter)) { notification in
                if let filterType = notification.userInfo?["filterType"] as? LibraryFilterType,
                   let filterValue = notification.userInfo?["filterValue"] as? String {
                    goToLibraryFilter(filterType, filterValue, notification.userInfo?["albumId"] as? Int64)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowTrackInfo"))) { notification in
                if let track = notification.userInfo?["track"] as? Track {
                    showTrackDetail(track)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenSettings"))) { _ in
                showingSettings.wrappedValue = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenSettingsAboutTab"))) { _ in
                showingSettings.wrappedValue = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SettingsSelectTab"),
                        object: SettingsView.SettingsTab.about
                    )
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToPlaylists)) { notification in
                if let playlistID = notification.userInfo?["playlistID"] as? UUID {
                    // Only animate tab switch if not already on playlists
                    if selectedTab.wrappedValue != .playlists {
                        withAnimation(.easeInOut(duration: AnimationDuration.standardDuration)) {
                            selectedTab.wrappedValue = .playlists
                        }
                    }
                    // Select the playlist in the sidebar
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        NotificationCenter.default.post(
                            name: .selectPlaylist,
                            object: nil,
                            userInfo: ["playlistID": playlistID]
                        )
                    }
                }
            }
    }
}

// MARK: - Create Playlist Sheet

struct CreatePlaylistSheet: View {
    @EnvironmentObject var playlistManager: PlaylistManager
    @Binding var isPresented: Bool
    @Binding var playlistName: String
    let tracksToAdd: [Track]
    let onCreate: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("New Playlist")
                .font(.headline)

            TextField("Playlist Name", text: $playlistName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 250)
                .onSubmit {
                    if !playlistName.isEmpty {
                        onCreate()
                    }
                }

            if !tracksToAdd.isEmpty {
                Text("Will add: \(tracksToAdd.count) tracks")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                Button("Cancel") {
                    playlistName = ""
                    isPresented = false
                }
                .keyboardShortcut(.escape)

                Button("Create") {
                    onCreate()
                }
                .keyboardShortcut(.return)
                .disabled(playlistName.isEmpty)
            }
        }
        .padding(30)
        .frame(width: 350)
    }
}

// MARK: - Window Accessor

struct WindowAccessor: NSViewRepresentable {
    let windowDelegate: WindowDelegate

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.delegate = windowDelegate
                window.identifier = NSUserInterfaceItemIdentifier(WindowIdentifier.mainWindow)
                window.setFrameAutosaveName(WindowIdentifier.mainWindow)
                WindowManager.shared.mainWindow = window
                window.title = ""
                window.isExcludedFromWindowsMenu = true
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Window Manager

class WindowManager {
    static let shared = WindowManager()
    weak var mainWindow: NSWindow?

    private init() {}
}

// MARK: - Preview

#Preview {
    ContentView()
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playbackManager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            NotificationManager.shared.isActivityInProgress = true
            coordinator.libraryManager.folders = [Folder(url: URL(fileURLWithPath: "/Music"))]
            return coordinator.libraryManager
        }())
        .environmentObject({
            let coordinator = AppCoordinator()
            return coordinator.playlistManager
        }())
}
