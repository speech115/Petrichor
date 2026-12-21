import SwiftUI

/// Unified editor for regular playlists, presented for both creating a new playlist
/// (`editingPlaylist == nil`) and editing an existing one.
///
/// The contents are split across two tabs so adding and removing never share a control:
/// - "Playlist" lists the staged contents (current tracks plus anything added this
///   session); each row removes, and a "Remove All" clears the lot.
/// - "Add Songs" is a library search; each result adds, and "Add All" adds every match.
///   Songs already in the playlist still appear in the matches but are dimmed and have no
///   add button, so the search stays a complete picture of the library.
///
/// The staged list is always the exact set that will be saved.
struct RegularPlaylistEditorSheet: View {
    @Binding var isPresented: Bool
    private let editingPlaylistID: UUID?
    private let originalName: String

    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    @State private var name: String
    @State private var selectedTab: Tab
    @State private var draft = Draft()
    @State private var search = Search()
    @State private var filter = Filter()

    init(isPresented: Binding<Bool>, editingPlaylist: Playlist?) {
        self._isPresented = isPresented
        self.editingPlaylistID = editingPlaylist?.id
        self.originalName = editingPlaylist?.name ?? ""
        _name = State(initialValue: editingPlaylist?.name ?? "")
        // Start on the relevant tab: an existing playlist opens to its contents, a new one
        // opens straight to search since there's nothing to show yet.
        _selectedTab = State(initialValue: editingPlaylist == nil ? .add : .playlist)
    }

    private var isEditing: Bool { editingPlaylistID != nil }

    private var isFiltering: Bool { filter.matchIDs != nil }

    var body: some View {
        VStack(spacing: 0) {
            PlaylistEditorHeader(title: isEditing ? String(localized: "Edit Playlist") : String(localized: "New Playlist")) {
                isPresented = false
            }

            Divider()

            PlaylistNameField(name: $name)

            TabbedButtons(items: [.playlist, .add], selection: $selectedTab, style: Self.tabStyle, animation: .transform)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

            Divider()

            switch selectedTab {
            case .playlist:
                playlistTab
            case .add:
                addTab
            }

            Divider()

            PlaylistEditorFooter(
                summary: draft.changeSummary,
                saveTitle: isEditing ? String(localized: "Save") : String(localized: "Create"),
                canSave: canSave,
                onCancel: { isPresented = false },
                onSave: { save() }
            )
        }
        .frame(width: 640, height: 700)
        .onAppear(perform: loadExistingTracks)
        .onDisappear {
            search.task?.cancel()
            filter.task?.cancel()
        }
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isEditing {
            return draft.addedCount > 0 || draft.removedCount > 0 || draft.isReordered || name != originalName
        }
        return true
    }

    // MARK: - Playlist Tab

    private var playlistTab: some View {
        let displayedTracks = filter.apply(to: draft.tracks)
        return VStack(spacing: 0) {
            if !draft.tracks.isEmpty {
                HStack(spacing: 8) {
                    SearchBox(text: $filter.text, placeholder: "Filter songs...", onChange: filterPlaylist)

                    Button("Remove", role: .destructive) {
                        removeDisplayed()
                    }
                    .buttonStyle(.bordered)
                    .frame(height: Self.controlHeight)
                    .disabled(displayedTracks.isEmpty)
                    .help(isFiltering ? String(localized: "Remove matching songs") : String(localized: "Remove all songs"))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Divider()
            }

            if draft.tracks.isEmpty {
                emptyPlaylistHint { selectedTab = .add }
            } else if displayedTracks.isEmpty {
                placeholder(Text("No songs match your filter").foregroundColor(.secondary))
            } else {
                // Drag rows to reorder (disabled while filtering, since the visible list is a
                // subset). The order is persisted on save.
                List {
                    ForEach(displayedTracks, id: \.id) { track in
                        TrackRow(
                            track: track,
                            accessory: .remove { draft.remove(track) },
                            isReorderable: !isFiltering
                        )
                        .listRowSeparator(.visible)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    }
                    .onMove(perform: isFiltering ? nil : { draft.move(from: $0, to: $1) })
                }
                .listStyle(.plain)
            }

            // Doubles as the drag affordance and explains how the manual order surfaces.
            // Hidden while filtering, where reordering is disabled.
            if draft.tracks.count > 1 && !isFiltering {
                Divider()
                reorderHint
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Add Tab

    private var addTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SearchBox(text: $search.text, placeholder: "Search your library...", onChange: performSearch)

                if draft.addableCount(of: search.phase.tracks) > 0 {
                    Button("Add All") {
                        draft.add(search.phase.tracks)
                    }
                    .buttonStyle(.bordered)
                    .frame(height: Self.controlHeight)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            switch search.phase {
            case .idle:
                placeholder(Text("Search your library to add songs").foregroundColor(.secondary))
            case .searching:
                searchingView
            case .results(let tracks) where tracks.isEmpty:
                placeholder(noResultsText(for: search.text))
            case .results(let tracks):
                List(tracks, id: \.id) { track in
                    let staged = track.trackId.map { draft.ids.contains($0) } ?? false
                    TrackRow(
                        track: track,
                        accessory: staged ? .inPlaylist : .add { draft.add([track]) }
                    )
                    .listRowSeparator(.visible)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                .listStyle(.plain)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Actions

extension RegularPlaylistEditorSheet {
    private func loadExistingTracks() {
        guard let playlistID = editingPlaylistID, draft.beginLoading() else { return }
        // Load off the main thread so opening the editor on a large playlist doesn't stall.
        Task {
            let tracks = libraryManager.getPlaylistTracksFull(for: playlistID)
            await MainActor.run {
                draft.finishLoading(tracks)
            }
        }
    }

    /// Removes the currently-visible tracks: everything when unfiltered, or just the matches
    /// when a filter is active (bulk remove by search criteria).
    private func removeDisplayed() {
        if let matchIDs = filter.matchIDs {
            draft.remove(ids: matchIDs)
        } else {
            draft.removeAll()
        }
    }

    private func filterPlaylist() {
        guard let query = filter.restart() else { return }
        // Same FTS5 path as the add search and library search; intersect with the staged
        // tracks at display time.
        filter.task = searchLibrary(for: query) { results in
            filter.matchIDs = Set(results.compactMap { $0.trackId })
        }
    }

    private func performSearch() {
        guard let query = search.restart() else { return }
        // Keep every match; tracks already in the playlist are shown dimmed (not hidden)
        // so the results stay a full picture of the library.
        search.task = searchLibrary(for: query) { results in
            search.phase = .results(results)
        }
    }

    /// Debounced FTS5 search of the whole library. `apply` runs unless a newer keystroke
    /// cancelled the task first.
    private func searchLibrary(for query: String, apply: @escaping @MainActor ([Track]) -> Void) -> Task<Void, Never> {
        let databaseManager = libraryManager.databaseManager
        return Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            guard !Task.isCancelled else { return }

            let results = LibrarySearch.searchTracks(
                [], with: query, populateArtwork: false, databaseManager: databaseManager
            )
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard !Task.isCancelled else { return }
                apply(results)
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        let edits = draft.edits
        let editingID = editingPlaylistID
        let newName = trimmedName != originalName ? trimmedName : nil

        isPresented = false

        Task<Void, Never> {
            if let editingID {
                await edits.apply(
                    to: editingID,
                    renamingTo: newName,
                    playlistManager: playlistManager,
                    libraryManager: libraryManager
                )
            } else {
                // Create: the staged list is the playlist's initial contents.
                let tracks = libraryManager.getTracksWithArtwork(byIds: edits.toAdd)
                await MainActor.run {
                    _ = playlistManager.createRegularPlaylist(name: trimmedName, tracks: tracks)
                }
            }
        }
    }
}

// MARK: - Preview

#Preview("Create") {
    RegularPlaylistEditorSheet(isPresented: .constant(true), editingPlaylist: nil)
        .environmentObject(LibraryManager())
        .environmentObject(PlaylistManager())
}

#Preview("Edit") {
    RegularPlaylistEditorSheet(
        isPresented: .constant(true),
        editingPlaylist: Playlist(name: "My Playlist", tracks: [])
    )
    .environmentObject(LibraryManager())
    .environmentObject(PlaylistManager())
}
