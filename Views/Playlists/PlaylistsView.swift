import SwiftUI

struct PlaylistsView: View {
    let playlistManager: PlaylistManager
    @ObservedObject private var playlistMetadata: PlaylistMetadataObservation
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var selectedPlaylist: Playlist?

    init(playlistManager: PlaylistManager, selectedPlaylist: Binding<Playlist?>) {
        self.playlistManager = playlistManager
        playlistMetadata = playlistManager.metadataObservation
        _selectedPlaylist = selectedPlaylist
    }

    var body: some View {
        if !libraryManager.shouldShowMainUI {
            NoMusicEmptyStateView(context: .mainWindow)
        } else {
            VStack(spacing: 0) {
                if let playlist = selectedPlaylist {
                    PlaylistDetailView(playlistID: playlist.id, playlistManager: playlistManager)
                        .id(playlist.id)
                } else {
                    emptySelectionView
                }
            }
            .onAppear {
                if selectedPlaylist == nil && !playlistMetadata.playlists.isEmpty {
                    selectedPlaylist = playlistMetadata.playlists.first
                }
            }
            .onChange(of: playlistMetadata.playlists.count) {
                if let selected = selectedPlaylist,
                   !playlistMetadata.playlists.contains(where: { $0.id == selected.id }) {
                    selectedPlaylist = playlistMetadata.playlists.first
                }
            }
        }
    }

    // MARK: - Empty Selection View

    private var emptySelectionView: some View {
        VStack(spacing: 20) {
            Image(systemName: Icons.musicNoteList)
                .font(.system(size: 60))
                .foregroundColor(.gray)

            Text("Select a Playlist")
                .font(.headline)

            Text("Choose a playlist from the sidebar to view its contents")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("Playlist View") {
    @Previewable @State var selectedPlaylist: Playlist?
    let manager = PlaylistManager()

    PlaylistsView(playlistManager: manager, selectedPlaylist: $selectedPlaylist)
        .environmentObject(manager)
        .environmentObject(AppCoordinator().playbackManager)
        .environmentObject(LibraryManager())
        .frame(width: 800, height: 600)
}
