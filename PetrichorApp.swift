import SwiftUI

@main
struct PetrichorApp: App {
    /// Opens the library database; `DatabaseUnavailableView` replaces the
    /// library when it does not open, and the menus act on nothing until it does.
    @StateObject private var launch = AppLaunch { AppCoordinator(databaseManager: $0) }
    @NSApplicationDelegateAdaptor(AppDelegate.self)
    var appDelegate

    init() {
        AppDelegate.registerUserDefaultsDefaults()
    }

    private var appCoordinator: AppCoordinator? { launch.running }

    @AppStorage("miniPlayerAlwaysOnTop")
    private var miniPlayerAlwaysOnTop = false

    @State private var menuUpdateTrigger = UUID()
    @Environment(\.openWindow)
    private var openWindow

    var body: some Scene {
        WindowGroup {
            if let appCoordinator {
                ContentView()
                    .environmentObject(appCoordinator.playbackManager)
                    .environmentObject(appCoordinator.playbackManager.playbackProgressState)
                    .environmentObject(appCoordinator.libraryManager)
                    .environmentObject(appCoordinator.playlistManager)
                    .onReceive(appCoordinator.playlistManager.$repeatMode) { _ in
                        menuUpdateTrigger = UUID()
                    }
                    .onReceive(appCoordinator.playbackManager.$currentTrack) { _ in
                        menuUpdateTrigger = UUID()
                    }
                    .onReceive(appCoordinator.playlistManager.$isShuffleEnabled) { _ in
                        menuUpdateTrigger = UUID()
                    }
            } else {
                DatabaseUnavailableView(launch: launch)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: ["main"])

        equalizerWindow

        reportProblemWindow

        acknowledgementsWindow

        .commands {
            // App Menu Commands
            appMenuCommands()

            // File Menu Commands
            fileMenuCommands()

            // Playback Menu
            playbackMenuCommands()

            // View Menu Commands
            viewMenuCommands()

            // Window Menu Commands
            windowMenuCommands()

            // Help Menu Commands
            helpMenuCommands()
        }
    }

    private var equalizerWindow: some Scene {
        WindowGroup("Equalizer", id: "equalizer") {
            if let appCoordinator {
                EqualizerView()
                    .environmentObject(appCoordinator.playbackManager)
            }
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 500, height: 300)
        .windowResizability(.contentSize)
    }

    private var reportProblemWindow: some Scene {
        WindowGroup("Report a Problem", id: "report-problem") {
            ReportProblemView()
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 560, height: 680)
        .windowResizability(.contentSize)
    }

    private var acknowledgementsWindow: some Scene {
        WindowGroup("License & Acknowledgements", id: "acknowledgements") {
            AcknowledgementsView()
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 640, height: 720)
        .windowResizability(.contentSize)
    }
}

extension PetrichorApp {
    // MARK: - App Menu Commands

    @CommandsBuilder
    private func appMenuCommands() -> some Commands {
        CommandGroup(replacing: .appSettings) {}

        CommandGroup(replacing: .appInfo) {
            aboutMenuItem()
        }

        CommandGroup(after: .appInfo) {
            settingsMenuItem()
        }
    }

    private func aboutMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(
                name: NSNotification.Name("OpenSettingsAboutTab"),
                object: nil
            )
        } label: {
            Label("About Petrichor", systemImage: Icons.infoCircle)
        }
    }

    private func settingsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(
                name: NSNotification.Name("OpenSettings"),
                object: nil
            )
        } label: {
            Label("Settings…", systemImage: Icons.settings)
        }
        .keyboardShortcut(",", modifiers: .command)
    }

    // MARK: - File Menu Commands

    @CommandsBuilder
    private func fileMenuCommands() -> some Commands {
        CommandGroup(replacing: .saveItem) {}

        CommandGroup(replacing: .newItem) {
            // New submenu
            Menu {
                newPlaylistMenuItem()
                newPlaylistFromSelectionMenuItem()
            } label: {
                Label("New", systemImage: "plus.square")
            }

            Divider()

            // Library submenu
            Menu {
                addFolderMenuItem()
                refreshLibraryMenuItem()
            } label: {
                Label("Library", image: "custom.music.note.rectangle.stack")
            }

            // Playlists submenu
            Menu {
                importPlaylistsMenuItem()
                exportPlaylistsMenuItem()
            } label: {
                Label("Playlists", systemImage: Icons.musicNoteList)
            }

            Divider()

            closeWindowMenuItem()
        }
    }

    private func closeWindowMenuItem() -> some View {
        Button {
            closeWindow()
        } label: {
            Label("Close", systemImage: "xmark")
        }
        .keyboardShortcut("w", modifiers: .command)
    }

    private func closeWindow() {
        guard let window = NSApp.keyWindow else { return }

        let isMainWindow = window.identifier?.rawValue == WindowIdentifier.mainWindow

        if isMainWindow {
            appCoordinator?.savePlaybackState()
            window.orderOut(nil)
        } else {
            window.close()
        }
    }

    // MARK: - New Menu Items

    private func newPlaylistMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.showCreatePlaylistModal()
        } label: {
            Label("Playlist", systemImage: Icons.musicNoteList)
        }
        .keyboardShortcut("n", modifiers: .command)
    }

    private func newPlaylistFromSelectionMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(
                name: .createPlaylistFromSelection,
                object: nil
            )
        } label: {
            Label("Playlist from Selection", systemImage: Icons.musicNoteList)
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }

    // MARK: - Library Menu Items

    private func addFolderMenuItem() -> some View {
        Button {
            guard let libraryManager = appCoordinator?.libraryManager else { return }
            AddFolderPanel.present(then: libraryManager.addFolders)
        } label: {
            Label("Add Folder(s) to Library", systemImage: Icons.folderBadgePlus)
        }
        .keyboardShortcut("o", modifiers: .command)
    }

    private func refreshLibraryMenuItem() -> some View {
        Button {
            appCoordinator?.libraryManager.refreshLibrary()
        } label: {
            Label("Refresh Library Folders", systemImage: Icons.arrowClockwise)
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
    }

    // MARK: - Playlists Menu Items

    private func importPlaylistsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .importPlaylists, object: nil)
        } label: {
            Label("Import Playlist…", systemImage: "square.and.arrow.down")
        }
    }

    private func exportPlaylistsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .exportPlaylists, object: nil)
        } label: {
            Label("Export Playlist…", systemImage: "square.and.arrow.up")
        }
    }

    // MARK: - Playback Menu Commands

    @CommandsBuilder
    private func playbackMenuCommands() -> some Commands {
        CommandMenu("Playback") {
            playPauseMenuItem()
            favoriteMenuItem()

            Divider()

            shuffleMenuItem()
            repeatMenuItem()

            Divider()

            navigationMenuItems()

            Divider()

            volumeMenuItems()
        }
    }

    private func playPauseMenuItem() -> some View {
        Button {
            if appCoordinator?.playbackManager.currentTrack != nil {
                appCoordinator?.playbackManager.togglePlayPause()
            }
        } label: {
            // The Music app names the action the item will take.
            Label(
                appCoordinator?.playbackManager.isPlaying == true
                    ? String(localized: "Pause Playback") : String(localized: "Play"),
                systemImage: Icons.playPauseFill
            )
        }
        .keyboardShortcut(" ", modifiers: [])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }

    private func favoriteMenuItem() -> some View {
        Button {
            if let track = appCoordinator?.playbackManager.currentTrack {
                appCoordinator?.playlistManager.toggleFavorite(for: track)
                menuUpdateTrigger = UUID()
            }
        } label: {
            let isFavorite = appCoordinator?.playbackManager.currentTrack?.isFavorite == true

            Label(
                isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                systemImage: isFavorite ? Icons.starFill : Icons.star
            )
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
        .id(menuUpdateTrigger)
    }

    private func shuffleMenuItem() -> some View {
        Toggle(isOn: Binding(
            get: { appCoordinator?.playlistManager.isShuffleEnabled ?? false },
            set: { _ in
                appCoordinator?.playlistManager.toggleShuffle()
                menuUpdateTrigger = UUID()
            }
        )) {
            Label("Shuffle Mode", systemImage: Icons.shuffleFill)
        }
        .keyboardShortcut("s", modifiers: .command)
        .id(menuUpdateTrigger)
    }

    private func repeatMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.toggleRepeatMode()
            menuUpdateTrigger = UUID()
        } label: {
            Label(
                repeatModeLabel,
                systemImage: Icons.repeatFill
            )
        }
        .keyboardShortcut("r", modifiers: .command)
        .id(menuUpdateTrigger)
    }

    @ViewBuilder
    private func navigationMenuItems() -> some View {
        nextMenuItem()
        previousMenuItem()
        seekForwardMenuItem()
        seekBackwardMenuItem()
    }

    private func nextMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playNextTrack()
        } label: {
            Label(
                "Next Track",
                systemImage: Icons.nextFill
            )
        }
        .keyboardShortcut(.rightArrow, modifiers: .command)
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }

    private func previousMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playPreviousTrack()
        } label: {
            Label(
                "Previous Track",
                systemImage: Icons.previousFIll
            )
        }
        .keyboardShortcut(.leftArrow, modifiers: .command)
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }

    private func seekForwardMenuItem() -> some View {
        Button {
            if let playbackManager = appCoordinator?.playbackManager,
               let currentTrack = playbackManager.currentTrack {
                let newTime = min(
                    playbackManager.currentTime + 10,
                    currentTrack.duration
                )
                playbackManager.seekTo(time: newTime)
            }
        } label: {
            Label(
                "Seek Forward",
                systemImage: Icons.forwardFill
            )
        }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }

    private func seekBackwardMenuItem() -> some View {
        Button {
            if let playbackManager = appCoordinator?.playbackManager,
               playbackManager.currentTrack != nil {
                let newTime = max(
                    playbackManager.currentTime - 10,
                    0
                )
                playbackManager.seekTo(time: newTime)
            }
        } label: {
            Label(
                "Seek Backward",
                systemImage: Icons.backwardFill
            )
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
        .disabled(appCoordinator?.playbackManager.currentTrack == nil)
    }

    @ViewBuilder
    private func volumeMenuItems() -> some View {
        volumeUpMenuItem()
        volumeDownMenuItem()
    }

    private func volumeUpMenuItem() -> some View {
        Button {
            guard let playbackManager = appCoordinator?.playbackManager else { return }
            playbackManager.setVolume(min(playbackManager.volume + 0.05, 1.0))
        } label: {
            Label(
                "Volume Up",
                systemImage: Icons.volumeIncrease
            )
        }
        .keyboardShortcut(.upArrow, modifiers: .command)
    }

    private func volumeDownMenuItem() -> some View {
        Button {
            guard let playbackManager = appCoordinator?.playbackManager else { return }
            playbackManager.setVolume(max(playbackManager.volume - 0.05, 0.0))
        } label: {
            Label(
                "Volume Down",
                systemImage: Icons.volumeDecrease
            )
        }
        .keyboardShortcut(.downArrow, modifiers: .command)
    }

    // MARK: - Window Menu Commands

    @CommandsBuilder
    private func windowMenuCommands() -> some Commands {
        CommandGroup(before: .windowList) {
            Button {
                openWindow(id: "equalizer")
            } label: {
                Label(
                    "Equalizer",
                    systemImage: "slider.vertical.3"
                )
            }
            .keyboardShortcut("e", modifiers: [.command, .option])

            Button {
                MiniPlayerWindowManager.shared.show()
            } label: {
                Label(
                    "Mini Player",
                    systemImage: Icons.miniPlayer
                )
            }
            .keyboardShortcut("m", modifiers: [.command, .option])
            .disabled(appCoordinator?.playbackManager.currentTrack == nil)

            Button {
                NotificationCenter.default.post(name: .toggleImmersivePlayer, object: nil)
            } label: {
                Label(
                    "Immersive Mode",
                    systemImage: Icons.immersive
                )
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(appCoordinator?.playbackManager.currentTrack == nil)

            Divider()
        }
    }

    // MARK: - View Menu Commands

    @CommandsBuilder
    private func viewMenuCommands() -> some Commands {
        CommandGroup(after: .toolbar) {
            focusSearchMenuItem()
            miniPlayerOnTopToggle()
        }
    }

    private func miniPlayerOnTopToggle() -> some View {
        Toggle(isOn: $miniPlayerAlwaysOnTop) {
            Label("Keep Mini Player always on top", systemImage: Icons.miniPlayer)
        }
    }

    private func focusSearchMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .focusSearchField, object: nil)
        } label: {
            Label(
                "Find",
                systemImage: Icons.magnifyingGlass
            )
        }
        .keyboardShortcut("f", modifiers: .command)
    }

    // MARK: - Help Menu Commands

    @CommandsBuilder
    private func helpMenuCommands() -> some Commands {
        CommandGroup(replacing: .help) {
            projectHomepageMenuItem()
            sponsorProjectMenuItem()
            licenseMenuItem()
            Divider()
            helpMenuItem()
            reportProblemMenuItem()
        }
    }

    private func reportProblemMenuItem() -> some View {
        Button {
            openWindow(id: "report-problem")
        } label: {
            Label(
                "Report a Problem...",
                systemImage: "exclamationmark.bubble"
            )
        }
    }

    private func projectHomepageMenuItem() -> some View {
        Button {
            if let url = URL(string: About.appWebsite) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label(
                "Project Homepage",
                systemImage: "globe"
            )
        }
    }

    private func sponsorProjectMenuItem() -> some View {
        Button {
            if let url = URL(string: About.donate) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label(
                "Support Development",
                systemImage: "dollarsign.circle"
            )
        }
    }

    private func licenseMenuItem() -> some View {
        Button {
            openWindow(id: "acknowledgements")
        } label: {
            Label(
                "License & Acknowledgements",
                systemImage: "doc.text"
            )
        }
    }

    private func helpMenuItem() -> some View {
        Button {
            if let url = URL(string: About.appWiki) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label(
                "Petrichor User Guide",
                systemImage: "book.pages"
            )
        }
        .keyboardShortcut("?", modifiers: .command)
    }

    // MARK: - Helper Properties

    private var repeatModeLabel: String {
        switch appCoordinator?.playlistManager.repeatMode ?? .off {
        case .off: return String(localized: "Repeat: Off")
        case .one: return String(localized: "Repeat: Current Track")
        case .all: return String(localized: "Repeat: All")
        }
    }
}
