import SwiftUI

extension ExportPlaylistsSheet {
    // MARK: - Actions

    func selectAllPlaylists() {
        selectedPlaylistIds = Set(exportablePlaylists.map { $0.id })
        selectAll = true
    }

    func deselectAllPlaylists() {
        selectedPlaylistIds.removeAll()
        selectAll = false
    }

    func toggleSelection(for playlistId: UUID) {
        if selectedPlaylistIds.contains(playlistId) {
            selectedPlaylistIds.remove(playlistId)
            selectAll = false
        } else {
            selectedPlaylistIds.insert(playlistId)
        }
        updateSelectAllState()
    }

    func updateSelectAllState() {
        selectAll = selectedPlaylistIds.count == exportablePlaylists.count
    }

    func exportSelectedPlaylists() {
        guard !selectedPlaylistIds.isEmpty else { return }

        let playlistsToExport = exportablePlaylists.filter { selectedPlaylistIds.contains($0.id) }

        let panel = NSOpenPanel()
        panel.title = String(localized: "Export Playlists")
        panel.message = String(localized: "Choose where to save \(playlistsToExport.count) playlist files")
        panel.prompt = String(localized: "Export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        panel.begin { response in
            guard response == .OK, let directoryURL = panel.url else { return }

            isPresented = false
            NotificationManager.shared.startActivity(String(localized: "Exporting playlists..."))

            Task {
                let result = await playlistManager.exportPlaylists(playlistsToExport, to: directoryURL)

                await MainActor.run {
                    NotificationManager.shared.stopActivity()
                    showExportNotifications(result: result, directory: directoryURL)
                }
            }
        }
    }

    private func showExportNotifications(result: BulkExportResult, directory: URL) {
        var notifications: [(type: NotificationType, message: String)] = []

        for (playlistName, error) in result.failed {
            notifications.append((.error, String(localized: "Failed to export '\(playlistName)': \(error.localizedDescription)")))
        }

        if result.successful > 0 {
            let message = String(localized: "Exported \(result.successful) playlists to \(directory.lastPathComponent)")
            notifications.append((.info, message))
        }

        if result.totalPlaylists > 0 && result.successful == 0 {
            let message = String(localized: "Failed to export all \(result.totalPlaylists) playlists")
            notifications.append((.error, message))
        }

        for notification in notifications {
            NotificationManager.shared.addMessage(notification.type, notification.message)
        }
    }
}
