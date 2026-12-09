import SwiftUI

struct LibraryTabView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @Environment(\.dismiss)
    var dismiss

    @AppStorage("discoverUpdateInterval")
    private var discoverUpdateInterval: DiscoverUpdateInterval = .daily

    @AppStorage("discoverTrackCount")
    private var discoverTrackCount: Int = 50

    @State private var initialDiscoverTrackCount: Int = 0
    @State private var stableScanningState = false
    @State private var scanningStateTimer: Timer?
    @State private var isCommandKeyPressed = false
    @State private var modifierMonitor: AnyObject?

    private var isLibraryUpdateInProgress: Bool {
        libraryManager.isScanning || stableScanningState
    }

    var body: some View {
        Form {
            Section("Discover & Scanning") {
                Picker("Refresh Discover tracks", selection: $discoverUpdateInterval) {
                    ForEach(DiscoverUpdateInterval.allCases, id: \.self) { interval in
                        Text(interval.displayName).tag(interval)
                    }
                }
                .help("How often to refresh the Discover tracks list")
                .pickerStyle(.menu)

                HStack {
                    Text("Number of Discover tracks")
                    Spacer()
                    HStack(spacing: 4) {
                        Text("\(discoverTrackCount)")
                            .font(.system(.body, design: .monospaced))
                            .frame(minWidth: 40, alignment: .trailing)
                            .foregroundColor(.primary)
                        Stepper("", value: $discoverTrackCount, in: 1...200, step: 1)
                            .labelsHidden()
                            .controlSize(.mini)
                    }
                    .help("Number of tracks to show in Discover (1-200)")
                }
            }

            Section("Watched Folders") {
                InfoRow(
                    title: String(localized: "Refresh added library folders for updates"),
                    info: String(localized: "Hold the ⌘ key while clicking Refresh for a forced deep re-scan of all metadata.")
                ) {
                    Button(action: { libraryManager.refreshLibrary(hardRefresh: isCommandKeyPressed) }, label: {
                        Label(
                            isCommandKeyPressed ? String(localized: "Force Refresh") : String(localized: "Refresh"),
                            systemImage: isCommandKeyPressed ? Icons.arrowClockwiseCircle : Icons.arrowClockwise
                        )
                    })
                    .disabled(isLibraryUpdateInProgress)
                }
                InfoRow(
                    title: String(localized: "Optimize library database"),
                    // swiftlint:disable:next line_length
                    info: String(localized: "Removes references to library data that no longer exists on disk and compacts the database to reclaim space.")
                ) {
                    Button(action: { libraryManager.optimizeDatabase() }, label: {
                        Label("Optimize", systemImage: "sparkles")
                    })
                    .disabled(isLibraryUpdateInProgress)
                }
                WatchedFoldersList(
                    isLibraryUpdateInProgress: isLibraryUpdateInProgress,
                    isCommandKeyPressed: isCommandKeyPressed
                )
                PlaybackSyncFolderRow()
                InfoRow(
                    title: String(localized: "Reset all library data"),
                    info: String(localized: """
                        Removes all folders, tracks, and playlists. \
                        Use the checkbox in the confirmation dialog to optionally reset app preferences.
                        """)
                ) {
                    Button(action: showResetConfirmation) {
                        Label("Reset", systemImage: "trash.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(isLibraryUpdateInProgress)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(refreshOverlay)
        .onAppear {
            stableScanningState = libraryManager.isScanning
            initialDiscoverTrackCount = discoverTrackCount

            let monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                isCommandKeyPressed = event.modifierFlags.contains(.command)
                return event
            }
            modifierMonitor = monitor.map { $0 as AnyObject }
        }
        .onDisappear {
            scanningStateTimer?.invalidate()

            if let monitor = modifierMonitor {
                NSEvent.removeMonitor(monitor)
                modifierMonitor = nil
            }

            if discoverTrackCount != initialDiscoverTrackCount {
                Task { await libraryManager.refreshDiscoverTracks() }
            }
        }
        .onChange(of: libraryManager.isScanning) { _, newValue in
            updateStableScanningState(newValue)
        }
    }

    @ViewBuilder private var refreshOverlay: some View {
        if stableScanningState {
            ZStack {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()

                VStack(spacing: 20) {
                    ActivityAnimation(size: .medium)

                    VStack(spacing: 8) {
                        Text("Refreshing Library")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)

                        Text(libraryManager.scanStatusMessage.isEmpty ?
                             "Refreshing Library..." : libraryManager.scanStatusMessage)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(maxWidth: 250, minHeight: 32)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 40)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.thickMaterial)
                        .shadow(color: .black.opacity(0.2), radius: 10)
                )
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: stableScanningState)
        }
    }

    // MARK: - Helper Methods

    private func updateStableScanningState(_ isScanning: Bool) {
        scanningStateTimer?.invalidate()

        if isScanning {
            stableScanningState = true
        } else {
            scanningStateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                stableScanningState = false
            }
        }
    }

    private func resetLibraryData(alsoResetPreferences: Bool) {
        if let coordinator = AppCoordinator.shared {
            coordinator.playbackManager.stop()
            coordinator.playlistManager.clearQueue()
        }

        for key in ["SavedMusicFolders", "SavedMusicTracks", "SecurityBookmarks", "LastScanDate", "SavedPlaybackState", "SavedPlaybackUIState"] {
            UserDefaults.standard.removeObject(forKey: key)
        }

        if alsoResetPreferences, let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
            UserDefaults.standard.synchronize()
            Logger.info("All app preferences reset along with library data")
        }

        Task {
            do {
                try await libraryManager.resetAllData()
                AppCoordinator.shared?.playlistManager.loadPlaylists()
                Logger.info("All library data has been reset")
            } catch {
                Logger.error("Failed to reset library data: \(error)")
            }
        }
    }

    private func showRestartAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Restart Required")
        alert.informativeText = String(localized: "App preferences have been reset. Please restart Petrichor for changes to take full effect.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Quit Now"))
        alert.addButton(withTitle: String(localized: "Later"))

        if alert.runModal() == .alertFirstButtonReturn {
            exit(0)
        }
    }

    private func showResetConfirmation() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Reset Library Data")
        alert.informativeText = String(localized: """
            This will permanently remove all library data, including added folders, tracks, \
            and playlists. This action cannot be undone.
            """)
        alert.alertStyle = .critical
        alert.icon = nil

        let resetButton = alert.addButton(withTitle: String(localized: "Reset All Data"))
        resetButton.hasDestructiveAction = true

        alert.addButton(withTitle: String(localized: "Cancel"))

        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Also reset app preferences")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let alsoResetPreferences = alert.suppressionButton?.state == .on

        dismiss()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            resetLibraryData(alsoResetPreferences: alsoResetPreferences)

            if alsoResetPreferences {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showRestartAlert()
                }
            }
        }
    }
}

/// A Watched Folders row: its title, a ? button whose popover explains it,
/// and its action on the trailing edge.
private struct InfoRow<Action: View>: View {
    let title: String
    let info: String
    @ViewBuilder let action: () -> Action

    @State private var isShowingInfo = false

    var body: some View {
        HStack {
            Text(title)
            Button { isShowingInfo.toggle() } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isShowingInfo, arrowEdge: .trailing) {
                Text(info)
                    .font(.system(size: 12))
                    .padding(10)
                    .frame(width: 240)
            }

            Spacer()

            action()
        }
    }
}

#Preview {
    LibraryTabView()
        .environmentObject(LibraryManager())
        .frame(width: 600, height: 500)
}
