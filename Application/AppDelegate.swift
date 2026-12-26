//
// AppDelegate class
//
// This class handles app launch and termination pre/post tasks as well as Dock icon controls setup.
//

import AppKit
import Foundation

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private var externalLibraryObserver: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppDelegate.registerUserDefaultsDefaults()

        let colorMode = (UserDefaults.standard.string(forKey: "colorMode") ?? "auto").lowercased()
        switch colorMode {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator = AppCoordinator.shared else { return .terminateNow }
        if NotificationManager.shared.isActivityInProgress, !confirmQuitDuringActivity(coordinator) {
            return .terminateCancel
        }

        Task {
            await coordinator.playbackJournal.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func confirmQuitDuringActivity(_ coordinator: AppCoordinator) -> Bool {
        let isResumable = coordinator.libraryManager.databaseManager.isActiveBackgroundMigrationResumable()
        let alert = NSAlert()
        alert.alertStyle = isResumable ? .informational : .warning
        alert.messageText = String(localized: "Library Optimization in Progress")

        if isResumable {
            alert.informativeText = String(localized: "This will automatically continue where it left off on next launch.")
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Continue"))
        } else {
            alert.informativeText = String(localized: """
                Quitting now will cancel the current operation. It will need to start over on next launch, \
                which may take a while.
                """)
            alert.addButton(withTitle: String(localized: "Quit Anyway"))
            alert.addButton(withTitle: String(localized: "Cancel"))
        }
        return alert.runModal() == .alertFirstButtonReturn
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !Self.isUnitTestHost else { return }
        AppCoordinator.shared?.playbackManager.refreshAfterReturningToForeground()
        AppCoordinator.shared?.libraryManager.reconcileMacLibraryInBackground()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Logger.info("App is terminating...")
        if let observer = externalLibraryObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            externalLibraryObserver = nil
        }
        if let coordinator = AppCoordinator.shared {
            coordinator.savePlaybackState()
            coordinator.playbackManager.stopGracefully()
            coordinator.libraryManager.databaseManager.checkpoint()
        }

        let inMemoryLibrary = DiagnosticSnapshot.captureInMemoryLibraryFields()
        let databaseManager = AppCoordinator.shared?.libraryManager.databaseManager
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            DiagnosticSnapshot.write(phase: "Termination", inMemoryLibrary: inMemoryLibrary, database: databaseManager)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 2.0) == .timedOut {
            Logger.warning("Termination diagnostic snapshot timed out")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureLogging()
        let inMemoryLibrary = DiagnosticSnapshot.captureInMemoryLibraryFields()
        let databaseManager = AppCoordinator.shared?.libraryManager.databaseManager
        DispatchQueue.global(qos: .utility).async {
            DiagnosticSnapshot.write(phase: "Launch", inMemoryLibrary: inMemoryLibrary, database: databaseManager)
        }
        NSWindow.allowsAutomaticWindowTabbing = false
        DispatchQueue.main.async { self.removeUnwantedMenus() }
        NSApp.windows.first?.makeKeyAndOrderFront(nil)

        observeDockRefreshNotification("PlaybackStateChanged")
        observeDockRefreshNotification("CurrentTrackChanged")
        if !Self.isUnitTestHost {
            externalLibraryObserver = LibraryManager.observeExternalLibraryChanges()
            AppCoordinator.shared?.libraryManager.reconcileMacLibraryInBackground()
        }
        Logger.info("App finished launching")
    }

    private func configureLogging() {
        _ = Logger.shared
        Logger.installCrashHandler()
        Logger.info("Petrichor starting up...")
        Logger.info("Log file location: \(Logger.logFileURL?.path ?? "unknown")")
        #if DEBUG
        Logger.setMinimumLogLevel(.info)
        #else
        Logger.setMinimumLogLevel(.warning)
        #endif
    }

    private func observeDockRefreshNotification(_ name: String) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(trackChanged),
            name: NSNotification.Name(name),
            object: nil
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        if let window = WindowManager.shared.mainWindow {
            window.makeKeyAndOrderFront(nil)
            return false
        }
        return true
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        WindowManager.shared.mainWindow?.makeKeyAndOrderFront(nil)
        return false
    }

    // MARK: - Dock Menu

    @objc
    private func trackChanged() {
        NSApp.dockTile.display()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let coordinator = AppCoordinator.shared else { return menu }

        populateNowPlayingSection(into: menu, playbackManager: coordinator.playbackManager)
        menu.addItem(NSMenuItem.separator())
        populatePlaybackModeSection(into: menu, playlistManager: coordinator.playlistManager)
        menu.addItem(NSMenuItem.separator())
        populateTransportSection(into: menu, playbackManager: coordinator.playbackManager)
        return menu
    }

    private func populateNowPlayingSection(into menu: NSMenu, playbackManager: PlaybackManager) {
        menu.addItem(makeDockItem(title: String(localized: "Now Playing"), enabled: false))
        guard let track = playbackManager.currentTrack else {
            menu.addItem(makeDockItem(title: "  " + String(localized: "No track playing"), enabled: false))
            return
        }

        menu.addItem(makeDockItem(title: "  \(track.title)", enabled: false))
        let subtitle = (!track.album.isEmpty && track.album != "Unknown Album")
            ? "  \(track.artist) – \(track.album)"
            : "  \(track.artist)"
        menu.addItem(makeDockItem(title: subtitle, enabled: false))

        let favoriteTitle = track.isFavorite
            ? String(localized: "Remove from Favorites")
            : String(localized: "Add to Favorites")
        menu.addItem(makeDockItem(title: favoriteTitle, action: #selector(toggleFavorite)))
    }

    private func populatePlaybackModeSection(into menu: NSMenu, playlistManager: PlaylistManager) {
        let repeatMenu = NSMenu()
        repeatMenu.autoenablesItems = false
        repeatMenu.addItem(makeDockItem(
            title: String(localized: "Off"),
            action: #selector(setRepeatOff),
            state: playlistManager.repeatMode == .off ? .on : .off
        ))
        repeatMenu.addItem(makeDockItem(
            title: String(localized: "One"),
            action: #selector(setRepeatOne),
            state: playlistManager.repeatMode == .one ? .on : .off
        ))
        repeatMenu.addItem(makeDockItem(
            title: String(localized: "All"),
            action: #selector(setRepeatAll),
            state: playlistManager.repeatMode == .all ? .on : .off
        ))
        let repeatMenuItem = NSMenuItem(title: String(localized: "Repeat"), action: nil, keyEquivalent: "")
        repeatMenuItem.submenu = repeatMenu
        menu.addItem(repeatMenuItem)

        menu.addItem(makeDockItem(
            title: String(localized: "Shuffle"),
            action: #selector(toggleShuffle),
            state: playlistManager.isShuffleEnabled ? .on : .off
        ))
    }

    private func populateTransportSection(into menu: NSMenu, playbackManager: PlaybackManager) {
        let hasTrack = playbackManager.currentTrack != nil
        let playPauseTitle = playbackManager.isPlaying ? String(localized: "Pause") : String(localized: "Play")
        menu.addItem(makeDockItem(title: playPauseTitle, action: #selector(togglePlayPause), enabled: hasTrack))
        menu.addItem(makeDockItem(title: String(localized: "Next"), action: #selector(playNext), enabled: hasTrack))
        menu.addItem(makeDockItem(title: String(localized: "Previous"), action: #selector(playPrevious), enabled: hasTrack))
    }

    private func makeDockItem(
        title: String,
        action: Selector? = nil,
        state: NSControl.StateValue = .off,
        enabled: Bool = true
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if action != nil { item.target = self }
        item.state = state
        item.isEnabled = enabled
        return item
    }

    // MARK: - Dock Menu Actions

    @objc
    private func toggleFavorite() {
        guard let coordinator = AppCoordinator.shared,
              let track = coordinator.playbackManager.currentTrack else { return }
        coordinator.playlistManager.toggleFavorite(for: track)
    }

    @objc
    private func setRepeatOff() { AppCoordinator.shared?.playlistManager.repeatMode = .off }

    @objc
    private func setRepeatOne() { AppCoordinator.shared?.playlistManager.repeatMode = .one }

    @objc
    private func setRepeatAll() { AppCoordinator.shared?.playlistManager.repeatMode = .all }

    @objc
    private func toggleShuffle() { AppCoordinator.shared?.playlistManager.toggleShuffle() }

    @objc
    private func togglePlayPause() { AppCoordinator.shared?.playbackManager.togglePlayPause() }

    @objc
    private func playNext() { AppCoordinator.shared?.playlistManager.playNextTrack() }

    @objc
    private func playPrevious() { AppCoordinator.shared?.playlistManager.playPreviousTrack() }

    // MARK: - Helper Methods

    private func removeUnwantedMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        if let formatMenu = mainMenu.item(withTitle: "Format") {
            mainMenu.removeItem(formatMenu)
        }
        if let viewSubmenu = mainMenu.item(withTitle: "View")?.submenu {
            viewSubmenu.item(withTitle: "Show Tab Bar").map(viewSubmenu.removeItem)
            viewSubmenu.item(withTitle: "Show All Tabs").map(viewSubmenu.removeItem)
        }
    }

    static func registerUserDefaultsDefaults() {
        UserDefaults.standard.register(defaults: [
            "startAtLogin": false,
            "hideDuplicateTracks": true,
            "colorMode": "Auto",
            "showFoldersTab": false,
            "showTrackTechnicalInfo": true,
            "tintPlaybackControls": true,
            "tintNowPlayingBackground": true,
            "discoverUpdateInterval": "weekly",
            "discoverTrackCount": 50
        ])
    }
}
