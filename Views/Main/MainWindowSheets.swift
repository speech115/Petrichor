import SwiftUI
import UniformTypeIdentifiers

/// The main window's sheets and the menu commands that open them: Settings, the
/// playlist editors, playlist import and export, and merging library entities.
struct MainWindowSheets: ViewModifier {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    // Two flags, not one optional sheet: a menu command can ask for one sheet
    // while the other is up, and an enum would swap the open sheet out.
    @State private var showingSettings = false
    @State private var showingExportPlaylistSheet = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showingSettings) {
                SettingsView()
                    .environmentObject(libraryManager)
            }
            .sheet(isPresented: $playlistManager.showingCreatePlaylistModal) { createPlaylistSheet }
            .sheet(isPresented: $playlistManager.showingSmartPlaylistEditor) { smartPlaylistEditor }
            .sheet(isPresented: $playlistManager.showingRegularPlaylistEditor) { regularPlaylistEditor }
            .sheet(isPresented: $showingExportPlaylistSheet) {
                ExportPlaylistsSheet(isPresented: $showingExportPlaylistSheet)
                    .environmentObject(playlistManager)
            }
            .sheet(item: $libraryManager.pendingMergeRequest) { request in
                MergeEntitySheet(request: request)
                    .environmentObject(libraryManager)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenSettings"))) { _ in
                showingSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenSettingsAboutTab"))) { _ in
                openSettingsAboutTab()
            }
            .onReceive(NotificationCenter.default.publisher(for: .importPlaylists)) { _ in
                importPlaylists()
            }
            .onReceive(NotificationCenter.default.publisher(for: .exportPlaylists)) { _ in
                showingExportPlaylistSheet = true
            }
    }

    private var createPlaylistSheet: some View {
        CreatePlaylistSheet(
            isPresented: $playlistManager.showingCreatePlaylistModal,
            playlistName: $playlistManager.newPlaylistName,
            tracksToAdd: playlistManager.tracksToAddToNewPlaylist
        ) {
            playlistManager.createPlaylistFromModal()
        }
        .environmentObject(playlistManager)
    }

    private var smartPlaylistEditor: some View {
        SmartPlaylistEditorSheet(
            isPresented: $playlistManager.showingSmartPlaylistEditor,
            editingPlaylist: playlistManager.smartPlaylistToEdit
        )
        .environmentObject(playlistManager)
    }

    private var regularPlaylistEditor: some View {
        RegularPlaylistEditorSheet(
            isPresented: $playlistManager.showingRegularPlaylistEditor,
            editingPlaylist: playlistManager.regularPlaylistToEdit
        )
        .environmentObject(libraryManager)
        .environmentObject(playlistManager)
    }

    private func openSettingsAboutTab() {
        showingSettings = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(
                name: NSNotification.Name("SettingsSelectTab"),
                object: SettingsView.SettingsTab.about
            )
        }
    }

    // MARK: - Playlist Import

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
            importPlaylists(from: panel.urls)
        }
    }

    private func importPlaylists(from urls: [URL]) {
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

    private func showImportNotifications(result: BulkImportResult) {
        for error in result.results.compactMap(\.error) {
            NotificationManager.shared.addMessage(.error, error.localizedDescription)
        }

        if result.withWarnings > 0 {
            NotificationManager.shared.addMessage(
                .warning,
                String(localized: "Imported \(result.withWarnings) playlists with \(result.totalTracksMissing) missing tracks")
            )
        }

        if result.successful > 0 {
            NotificationManager.shared.addMessage(
                .info,
                String(localized: "Successfully imported \(result.successful) playlists (\(result.totalTracksImported) tracks)")
            )
        }

        if result.totalFiles > 0 && result.successful == 0 && result.withWarnings == 0 {
            NotificationManager.shared.addMessage(.error, String(localized: "Failed to import all \(result.totalFiles) playlists"))
        }
    }
}
