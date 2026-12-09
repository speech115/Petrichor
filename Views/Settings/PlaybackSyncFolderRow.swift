import SwiftUI
import UniformTypeIdentifiers

struct PlaybackSyncFolderRow: View {
    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var showingPicker = false
    @State private var folderName: String? = PlaybackJournalFiles.sharedFolderDisplayName()

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Playback Sync Folder"))
                Text(
                    folderName.map {
                        String(localized: "Syncing playback history and favorites via \"\($0)\" (iCloud Drive).")
                    } ?? String(localized: "Choose a shared iCloud Drive folder to sync plays and favorites with iPhone.")
                )
                .font(.caption)
                .foregroundColor(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    showingPicker = true
                } label: {
                    Label(
                        folderName == nil
                            ? String(localized: "Choose Folder")
                            : String(localized: "Change"),
                        systemImage: Icons.folderFill
                    )
                }
                if folderName != nil {
                    Button(role: .destructive) {
                        PlaybackJournalFiles.clearSharedFolder()
                        folderName = nil
                    } label: {
                        Text(String(localized: "Reset"))
                    }
                }
            }
        }
        .onAppear {
            folderName = PlaybackJournalFiles.sharedFolderDisplayName()
        }
        .fileImporter(
            isPresented: $showingPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                do {
                    try PlaybackJournalFiles.saveSharedFolder(url)
                    folderName = PlaybackJournalFiles.sharedFolderDisplayName() ?? url.lastPathComponent
                    Task { await libraryManager.applyPeerJournal() }
                } catch {
                    Logger.error("Failed to save sync folder bookmark: \(error)")
                    NotificationManager.shared.addMessage(.error, String(localized: "Failed to save sync folder"))
                }
            }
        }
    }
}
