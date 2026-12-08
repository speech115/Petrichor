import SwiftUI

struct AddToPlaylistSheet: View {
    private enum SheetPhase {
        case idle
        case saving
        case failed
        case creating(name: String)
    }

    let track: Track
    let playlistManager: PlaylistManager
    @ObservedObject private var catalog: PlaylistMetadataObservation
    @Environment(\.dismiss)
    private var dismiss
    @State private var query = ""
    @State private var phase: SheetPhase = .idle

    init(track: Track, playlistManager: PlaylistManager) {
        self.track = track
        self.playlistManager = playlistManager
        catalog = playlistManager.metadataObservation
    }

    private var isSaving: Bool {
        if case .saving = phase { return true }
        return false
    }

    private var isShowingCreate: Binding<Bool> {
        Binding(
            get: {
                if case .creating = phase { return true }
                return false
            },
            set: { presented in
                if presented {
                    phase = .creating(name: "")
                } else if case .creating = phase {
                    phase = .idle
                }
            }
        )
    }

    private var isFailed: Binding<Bool> {
        Binding(
            get: {
                if case .failed = phase { return true }
                return false
            },
            set: { presented in
                if presented {
                    phase = .failed
                } else if case .failed = phase {
                    phase = .idle
                }
            }
        )
    }

    private var playlistName: Binding<String> {
        Binding(
            get: {
                if case .creating(let name) = phase { return name }
                return ""
            },
            set: { newValue in
                if case .creating = phase {
                    phase = .creating(name: newValue)
                }
            }
        )
    }

    private var playlists: [Playlist] {
        catalog.playlists.filter {
            $0.type == .regular && $0.isContentEditable
                && (query.isEmpty || PlaylistDisplay.name(for: $0).localizedCaseInsensitiveContains(query))
        }
        .sorted { PlaylistDisplay.name(for: $0).localizedStandardCompare(PlaylistDisplay.name(for: $1)) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    phase = .creating(name: "")
                } label: {
                    Label("New Playlist", systemImage: "plus")
                }
                .disabled(isSaving)
                ForEach(playlists) { playlist in
                    let contains = playlistManager.playlistContainsTrack(track, in: playlist)
                    Button {
                        add(to: playlist)
                    } label: {
                        HStack {
                            Text(PlaylistDisplay.name(for: playlist))
                                .foregroundStyle(.primary)
                            Spacer()
                            if contains {
                                Label("Added", systemImage: "checkmark")
                                    .font(.subheadline)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(contains || isSaving)
                }
                if playlists.isEmpty {
                    Text(query.isEmpty ? String(localized: "Create a playlist to add this song.") : String(localized: "No Playlists Found"))
                        .foregroundStyle(.secondary)
                }
            }
            .searchable(text: $query, prompt: Text("Search Playlists"))
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .alert("New Playlist", isPresented: isShowingCreate) {
                TextField("Playlist Name", text: playlistName)
                Button("Cancel", role: .cancel) { phase = .idle }
                Button("Create") {
                    let trimmed = playlistName.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    playlistManager.createRegularPlaylist(name: trimmed, tracks: [track])
                    dismiss()
                }
                .disabled(playlistName.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Unable to Add Songs", isPresented: isFailed) {
                Button("OK", role: .cancel) { phase = .idle }
            } message: { Text("The playlist could not be saved. Try again.") }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func add(to playlist: Playlist) {
        phase = .saving
        Task {
            if await playlistManager.addTracksToPlaylist(tracks: [track], playlistID: playlist.id) {
                UIAccessibility.post(notification: .announcement, argument: String(localized: "Added to \(PlaylistDisplay.name(for: playlist))"))
                phase = .idle
            } else {
                phase = .failed
            }
        }
    }
}
