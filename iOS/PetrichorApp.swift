//
// PetrichorApp (iOS)
//
// iOS entry point. Owns the AppCoordinator (through `AppLaunch`, which shows
// `DatabaseUnavailableView` instead when the library database does not open)
// and the shared environment objects, and saves playback state when the app
// leaves the foreground. The audio
// session itself is configured by `AudioSessionController`, activated by
// `AVQueuePlayerBackend` on first playback.
//

import Combine
import OSLog
import SwiftUI

/// The app's brand accent: Music's blue (its Library tab on iOS 27 measures
/// #0277FC, the system blue). System blue gives 4.0:1 on white, so light mode
/// deepens it to #0066E0: 5.3:1 on white, 4.7:1 on the grouped background.
/// Dark mode lifts the system's dark blue #0A84FF (3.8:1 on inset row cells)
/// to #2997FF: 4.6:1 on inset cells, 5.6:1 on the grouped background.
extension Color {
    static let brandAccent = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.161, green: 0.592, blue: 1.0, alpha: 1)
        }
        return UIColor(red: 0.0, green: 0.4, blue: 0.878, alpha: 1)
    })
}

@main
struct PetrichorApp: App {
    @StateObject private var launch: AppLaunch<AppCoordinator>
    @Environment(\.scenePhase)
    private var scenePhase

    // Home, the tab on screen at launch, has every shelf ready before the tab
    // interface appears, so nothing pops in or shifts under the reader.
    // Playlist covers follow right after, then the library's background work.
    @State private var isInterfacePrepared = false

    // The first .active arrives right after launch, when AppCoordinator.init
    // has already kicked off reconciliation; only later transitions back to
    // .active (return from background) are a reconciliation trigger.
    @State private var hasAppearedActiveOnce = false
    @State private var playbackSaver = BackgroundPlaybackSaver()
    private let launchStart = ContinuousClock.now
    /// Launch phases as Instruments intervals (Points of Interest); the log
    /// line below carries the same numbers off a device without Instruments.
    private static let signposter = OSSignposter(subsystem: "org.Petrichor.ios", category: .pointsOfInterest)

    init() {
        Self.seedDebugFixturesIfNeeded()

        // Settings shows this toggle on by default; without the registered
        // default, track queries read it as off and list duplicates.
        UserDefaults.standard.register(defaults: ["hideDuplicateTracks": true])
        GestureTips.configure()

        _launch = StateObject(wrappedValue: AppLaunch { databaseManager in
            let coordinator = AppCoordinator(databaseManager: databaseManager, deferLaunchWork: true)
            // Control Center buttons run their intents here, in the app's process.
            PlaybackControlActions.playPause = { [playbackManager = coordinator.playbackManager] in
                playbackManager.togglePlayPause()
            }
            PlaybackControlActions.nextTrack = { [playlistManager = coordinator.playlistManager] in
                playlistManager.playNextTrack()
            }
            return coordinator
        } didReset: { coordinator in
            SpotlightIndexer.scheduleReset(with: coordinator.libraryManager.databaseManager)
        })
    }

    private static func seedDebugFixturesIfNeeded() {
        #if DEBUG
        // UI tests are self-sufficient: launched with `--uitest-seed-fixtures`,
        // the app seeds Documents/Music with the smoke-test fixtures before
        // AppCoordinator kicks off the launch reconciliation, so a clean
        // simulator needs no manual `simctl push`. Nothing runs without the
        // argument, and the whole path is DEBUG-only.
        if ProcessInfo.processInfo.arguments.contains(uitestSeedFixturesLaunchArgument) {
            do {
                try seedUITestFixturesIfNeeded()
            } catch {
                Logger.error("Failed to seed UI-test fixtures: \(error)")
            }
        }
        // The CI benchmark's library (PerformanceUITests): 1500 tracks and a
        // 1200-track playlist, generated once per simulator.
        if ProcessInfo.processInfo.arguments.contains(perfSeedLibraryLaunchArgument) {
            do {
                try seedPerfLibraryIfNeeded()
            } catch {
                Logger.error("Failed to seed the benchmark library: \(error)")
            }
        }
        PerfFrameMonitor.startIfEnabled()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            if let appCoordinator = launch.running {
                libraryRoot(appCoordinator)
            } else {
                DatabaseUnavailableView(launch: launch)
                    .tint(.brandAccent)
                    .onAppear { ColorMode.current.apply() }
            }
        }
    }

    private func libraryRoot(_ appCoordinator: AppCoordinator) -> some View {
        Group {
            if isInterfacePrepared {
                ContentView(
                    libraryManager: appCoordinator.libraryManager,
                    playlistManager: appCoordinator.playlistManager,
                    playbackManager: appCoordinator.playbackManager
                )
            } else {
                Color(uiColor: .systemBackground).ignoresSafeArea()
            }
        }
            .task { await prepareLaunchInterface(appCoordinator) }
            .environmentObject(appCoordinator.playbackManager)
            .environmentObject(appCoordinator.playbackManager.playbackProgressState)
            .environmentObject(appCoordinator.libraryManager)
            .environmentObject(appCoordinator.playlistManager)
            .tint(.brandAccent)
            .onAppear {
                // Re-apply the stored color scheme: overrideUserInterfaceStyle
                // does not survive a relaunch on its own.
                ColorMode.current.apply()
                // Opened by Try Again in an already active scene: that first
                // .active will never arrive, so the next one is a real return
                // from background and must reconcile.
                if scenePhase == .active { hasAppearedActiveOnce = true }
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase, appCoordinator: appCoordinator)
            }
    }

    private func prepareLaunchInterface(_ appCoordinator: AppCoordinator) async {
        guard !isInterfacePrepared else { return }
        let library = appCoordinator.libraryManager
        let cache = LibraryScreenCache.shared
        let homeInterval = Self.signposter.beginInterval("Prepare Home")
        // Top Picks, above the recent albums, needs both Discover and the feed.
        async let discover: Void = cache.prepareDiscover(library)
        _ = await cache.prepareRecentAlbums(library)
        _ = await cache.prepareHomeFeed(library)
        await discover
        Self.signposter.endInterval("Prepare Home", homeInterval)
        guard !Task.isCancelled else { return }
        let homeReady = ContinuousClock.now
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isInterfacePrepared = true }

        // Playlists is prepared before it can realistically be tapped;
        // ContentView's own task joins this same run.
        let tabsInterval = Self.signposter.beginInterval("Prepare other tabs")
        await cache.preparePlaylistPreviews(appCoordinator.playlistManager.playlists, library: library)
        Self.signposter.endInterval("Prepare other tabs", tabsInterval)
        Logger.info(
            "Launch: Home ready \((homeReady - launchStart).formatted(.units(allowed: [.milliseconds]))) after app init, "
                + "other tabs \((ContinuousClock.now - homeReady).formatted(.units(allowed: [.milliseconds]))) later"
        )

        // Only now the work no screen waits on: it competes for the
        // database readers and CPU the preparation above needs. The
        // iOS library is the app's own Documents folder, registered
        // and reconciled on every launch; it has no folder watcher.
        // Catches the search-index deletions reconciliation never
        // causes on its own: folder removal and entity merges, both
        // of which post `.libraryDataDidChange`. Registered only
        // now: launch's own entity load posts it too, and checking
        // the index then read every album and artist row cold while
        // Home was preparing. See `SpotlightIndexer.observeLibraryChanges()`.
        SpotlightIndexer.observeLibraryChanges()
        library.startLaunchWork()
        library.reconcileInBackground()
        library.observeExternalLibraryChanges()
    }

    private func handleScenePhaseChange(_ phase: ScenePhase, appCoordinator: AppCoordinator) {
        switch phase {
        case .active:
            // Whatever happened in the background (a call, a lock-screen
            // button, a missed engine event), the buttons show what the
            // player does now.
            appCoordinator.playbackManager.refreshAfterReturningToForeground()
            guard hasAppearedActiveOnce else {
                hasAppearedActiveOnce = true
                return
            }
            reconcileAfterForeground(appCoordinator.libraryManager)
        case .background, .inactive:
            playbackSaver.save(appCoordinator)
        @unknown default:
            break
        }
    }

    private func reconcileAfterForeground(_ libraryManager: LibraryManager) {
        // Reconciliation applies the other device's journal
        // once the files it names are scanned.
        Task(priority: .utility) {
            do {
                _ = try await libraryManager.reconcileAfterForegroundIfNeeded()
            } catch {
                Logger.error("Failed to reconcile the library after returning to foreground: \(error)")
            }
        }
    }
}

@MainActor
private final class BackgroundPlaybackSaver {
    private enum SaveState {
        case idle
        case saving(taskID: UIBackgroundTaskIdentifier)
        case rerunPending(taskID: UIBackgroundTaskIdentifier)

        var taskID: UIBackgroundTaskIdentifier {
            switch self {
            case .idle: return .invalid
            case .saving(let id), .rerunPending(let id): return id
            }
        }
    }

    private var state: SaveState = .idle

    func save(_ appCoordinator: AppCoordinator) {
        switch state {
        case .idle:
            let taskID = UIApplication.shared.beginBackgroundTask(withName: "Save playback state") { [weak self] in
                Task { @MainActor in
                    self?.endBackgroundSave()
                }
            }
            state = .saving(taskID: taskID)
            Task {
                await runSaveLoop(appCoordinator)
            }
        case .saving(let taskID):
            state = .rerunPending(taskID: taskID)
        case .rerunPending:
            break
        }
    }

    private func runSaveLoop(_ appCoordinator: AppCoordinator) async {
        while true {
            await appCoordinator.savePlaybackStateInBackground()
            switch state {
            case .rerunPending(let taskID):
                state = .saving(taskID: taskID)
            case .saving, .idle:
                endBackgroundSave()
                return
            }
        }
    }

    private func endBackgroundSave() {
        let identifier = state.taskID
        state = .idle
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}
