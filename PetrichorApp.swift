import SwiftUI

@main
struct PetrichorApp: App {
    private static let isUnitTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Opens the library database; `DatabaseUnavailableView` replaces the
    /// library when it does not open, and the menus act on nothing until it does.
    @StateObject private var launch = AppLaunch(autoOpen: !PetrichorApp.isUnitTestHost) {
        AppCoordinator(databaseManager: $0)
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self)
    var appDelegate

    init() {
        AppDelegate.registerUserDefaultsDefaults()
    }

    var appCoordinator: AppCoordinator? { launch.running }

    @AppStorage("miniPlayerAlwaysOnTop")
    var miniPlayerAlwaysOnTop = false

    @State var menuUpdateTrigger = UUID()
    @Environment(\.openWindow)
    var openWindow

    var body: some Scene {
        WindowGroup {
            if Self.isUnitTestHost {
                EmptyView()
            } else if let appCoordinator {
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
            appMenuCommands()
            fileMenuCommands()
            playbackMenuCommands()
            viewMenuCommands()
            windowMenuCommands()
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
