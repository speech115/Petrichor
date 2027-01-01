import Foundation

// MARK: - Draft

extension RegularPlaylistEditorSheet {
    /// Staged playlist contents: the source of truth for what the playlist will contain on
    /// save. Seeded from the existing playlist in edit mode (loaded on appear), grows as the
    /// user adds from the search tab and shrinks as they remove.
    struct Draft {
        /// The playlist's original membership, used to diff into add/remove sets on save.
        /// Never loaded in create mode.
        private enum Original {
            case notLoaded
            case loading
            case loaded(Set<Int64>)
        }

        /// What saving sends to the playlist. In create mode every staged track is in `toAdd`.
        struct Edits {
            let toAdd: [Int64]
            let toRemove: [Int64]
            /// Only set if the user actually dragged; add/remove alone keeps the existing
            /// order correct.
            let order: [Int64]?
        }

        private(set) var tracks: [Track] = []
        private var original = Original.notLoaded
        /// Set once the user drags to reorder, so save only rewrites positions when needed.
        private(set) var isReordered = false

        var ids: Set<Int64> {
            Set(tracks.compactMap(\.trackId))
        }

        private var originalIDs: Set<Int64> {
            if case .loaded(let ids) = original { return ids }
            return []
        }

        /// Tracks staged that weren't in the original playlist.
        var addedCount: Int {
            let original = originalIDs
            return tracks.filter { track in
                track.trackId.map { !original.contains($0) } ?? true
            }.count
        }

        /// Original tracks no longer staged.
        var removedCount: Int {
            let staged = ids
            return originalIDs.filter { !staged.contains($0) }.count
        }

        /// Concise pending-change summary shown bottom-left next to Cancel/Save; nil when
        /// nothing has changed yet.
        var changeSummary: String? {
            let added = addedCount
            let removed = removedCount
            if added > 0 && removed > 0 {
                return String(localized: "Add \(HelperUtils.songCount(added)), remove \(HelperUtils.songCount(removed))")
            }
            if added > 0 {
                return String(localized: "Add \(HelperUtils.songCount(added))")
            }
            if removed > 0 {
                return String(localized: "Remove \(HelperUtils.songCount(removed))")
            }
            return nil
        }

        var edits: Edits {
            let original = originalIDs
            let staged = ids
            let ordered = tracks.compactMap(\.trackId)
            return Edits(
                toAdd: ordered.filter { !original.contains($0) },
                toRemove: Array(original.filter { !staged.contains($0) }),
                order: isReordered ? ordered : nil
            )
        }

        /// Search matches not already staged (i.e. what "Add All" would add).
        func addableCount(of matches: [Track]) -> Int {
            let staged = ids
            return matches.filter { track in
                track.trackId.map { !staged.contains($0) } ?? true
            }.count
        }

        /// True the first time only, so the original contents load once.
        mutating func beginLoading() -> Bool {
            guard case .notLoaded = original else { return false }
            original = .loading
            return true
        }

        mutating func finishLoading(_ loaded: [Track]) {
            tracks = loaded
            original = .loaded(Set(loaded.compactMap(\.trackId)))
        }

        /// Stages the tracks not already staged, stamped as added now.
        mutating func add(_ newTracks: [Track]) {
            let staged = ids
            let now = Date()
            tracks += newTracks
                .filter { track in track.trackId.map { !staged.contains($0) } ?? false }
                .map { track -> Track in
                    var copy = track
                    copy.dateAdded = now
                    return copy
                }
        }

        mutating func remove(_ track: Track) {
            guard let trackId = track.trackId else { return }
            remove(ids: [trackId])
        }

        mutating func remove(ids: Set<Int64>) {
            tracks.removeAll { track in track.trackId.map { ids.contains($0) } ?? false }
        }

        mutating func removeAll() {
            tracks.removeAll()
        }

        mutating func move(from source: IndexSet, to destination: Int) {
            tracks.move(fromOffsets: source, toOffset: destination)
            isReordered = true
        }
    }

    // MARK: - Library Queries

    /// Where the Add Songs search stands.
    enum SearchPhase {
        case idle
        /// The previous matches stay live, still backing "Add All", until the new ones arrive.
        case searching(previous: [Track])
        case results([Track])

        var tracks: [Track] {
            switch self {
            case .idle: return []
            case .searching(let previous): return previous
            case .results(let tracks): return tracks
            }
        }
    }

    /// The Add Songs search: its text, phase, and the debounced task that will finish it.
    struct Search {
        var text = ""
        var phase = SearchPhase.idle
        var task: Task<Void, Never>?

        /// Cancels the running search and moves the phase for the new text. Returns the query
        /// to run, or nil when the text is too short to search.
        mutating func restart() -> String? {
            task?.cancel()
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch query.count {
            case 0:
                // Clearing the field mid-search keeps the spinner until the next keystroke.
                if case .searching = phase {
                    phase = .searching(previous: [])
                } else {
                    phase = .idle
                }
                return nil
            case 1:
                phase = .results([])
                return nil
            default:
                phase = .searching(previous: phase.tracks)
                return query
            }
        }
    }

    /// The Playlist-tab filter (FTS5-backed). `matchIDs` is nil when no filter is active;
    /// otherwise it holds the database IDs of the library tracks matching the query.
    struct Filter {
        var text = ""
        var matchIDs: Set<Int64>?
        var task: Task<Void, Never>?

        /// Cancels the running filter. Returns the query to run, or nil (clearing the
        /// filter) when the text is too short.
        mutating func restart() -> String? {
            task?.cancel()
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query.count >= 2 else {
                matchIDs = nil
                return nil
            }
            return query
        }

        /// The staged tracks shown in the Playlist tab: all of them, or just the matches.
        func apply(to tracks: [Track]) -> [Track] {
            guard let ids = matchIDs else { return tracks }
            return tracks.filter { track in track.trackId.map { ids.contains($0) } ?? false }
        }
    }
}

// MARK: - Saving

extension RegularPlaylistEditorSheet.Draft.Edits {
    @MainActor
    func apply(
        to playlistID: UUID,
        renamingTo newName: String?,
        playlistManager: PlaylistManager,
        libraryManager: LibraryManager
    ) async {
        if let newName,
           let playlist = await MainActor.run(body: { playlistManager.playlists.first { $0.id == playlistID } }) {
            await MainActor.run {
                playlistManager.renamePlaylist(playlist, newName: newName)
            }
        }

        if !toAdd.isEmpty {
            let tracksToAdd = libraryManager.getTracksWithArtwork(byIds: toAdd)
            await playlistManager.addTracksToPlaylist(tracks: tracksToAdd, playlistID: playlistID)
        }

        if !toRemove.isEmpty {
            let tracksToRemove = libraryManager.getTracksWithArtwork(byIds: toRemove)
            await playlistManager.removeTracksFromPlaylist(tracks: tracksToRemove, playlistID: playlistID)
        }

        if let order {
            // Persist the new positions, then mark this playlist as custom-sorted so the
            // detail view reflects the manual order (matching the old reorder sheet).
            await playlistManager.applyPlaylistTrackOrder(playlistID: playlistID, orderedTrackIds: order)
            await MainActor.run {
                PlaylistSortPreferences.set(.init(field: .custom, ascending: true), for: playlistID)
                NotificationCenter.default.post(
                    name: .trackTableSortChanged,
                    object: nil,
                    userInfo: ["isCustomSort": true]
                )
            }
        }

        if !toAdd.isEmpty || !toRemove.isEmpty {
            Logger.info("Updated playlist: added \(toAdd.count), removed \(toRemove.count) tracks")
        }
    }
}
