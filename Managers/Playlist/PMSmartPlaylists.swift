//
// PlaylistManager class extension
//
// This extension contains methods for managing smart playlists: creation, editing,
// on-demand track loading, and refreshing on library changes. It uses DatabaseManager
// methods internally to evaluate criteria and persist frozen snapshots.
//

import Foundation

extension PlaylistManager {
    // MARK: - Editor Presentation

    /// Present the editor to create a new smart playlist.
    func showCreateSmartPlaylistModal() {
        smartPlaylistToEdit = nil
        showingSmartPlaylistEditor = true
    }

    /// Present the editor pre-filled to edit an existing smart playlist's rules.
    func showEditSmartPlaylistModal(_ playlist: Playlist) {
        guard playlist.type == .smart else { return }
        smartPlaylistToEdit = playlist
        showingSmartPlaylistEditor = true
    }

    // MARK: - Live Match Count

    /// Count how many library tracks match a criteria's rules (ignores any limit), for the
    /// editor's live "Matches N songs" footer.
    func countMatches(for criteria: SmartPlaylistCriteria) async -> Int {
        guard let dbManager = libraryManager?.databaseManager else { return 0 }
        return await dbManager.countMatchesForCriteria(criteria)
    }

    // MARK: - Create / Edit

    /// Create a new user smart playlist from editor criteria.
    @discardableResult
    func createSmartPlaylist(name: String, criteria: SmartPlaylistCriteria) -> Playlist {
        let newPlaylist = Playlist(name: name, criteria: criteria, isUserEditable: true)

        // Insert and keep the sidebar grouping (smart first, then regular) consistent.
        playlists.append(newPlaylist)
        playlists = sortPlaylists(
            smart: playlists.filter { $0.type == .smart },
            regular: playlists.filter { $0.type == .regular }
        )

        Task {
            await persistSmartPlaylist(newPlaylist, criteria: criteria)
            NotificationCenter.default.post(
                name: .navigateToPlaylists,
                object: nil,
                userInfo: ["playlistID": newPlaylist.id]
            )
        }

        return newPlaylist
    }

    /// Update an existing smart playlist's name and criteria, then re-evaluate.
    func updateSmartPlaylistCriteria(playlistID: UUID, name: String, criteria: SmartPlaylistCriteria) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[index].type == .smart else { return }

        // Title-only change: the rules are unchanged, so skip the (expensive) re-evaluation
        // and snapshot rewrite and do a cheap metadata rename instead.
        if playlists[index].smartCriteria == criteria {
            if playlists[index].name != name {
                renamePlaylist(playlists[index], newName: name)
            }
            return
        }

        playlists[index].name = name
        playlists[index].smartCriteria = criteria
        playlists[index].dateModified = Date()
        // Invalidate cached tracks so the detail view reloads against the new rules.
        playlists[index].tracks = []

        let updated = playlists[index]
        Task {
            await persistSmartPlaylist(updated, criteria: criteria)
        }
    }

    /// Persist a smart playlist record and (re)materialize its contents.
    ///
    /// For auto-updating playlists this just saves the record and loads tracks via criteria.
    /// For frozen playlists it evaluates the criteria once and stores the result as a snapshot
    /// in `playlist_tracks` so it never re-runs on library changes.
    private func persistSmartPlaylist(_ playlist: Playlist, criteria: SmartPlaylistCriteria) async {
        guard let dbManager = libraryManager?.databaseManager else { return }
        do {
            // Saves the record and clears any existing track associations (e.g. a stale
            // snapshot when switching a playlist from frozen back to auto-updating).
            try await dbManager.savePlaylistAsync(playlist)

            if !criteria.autoUpdate {
                // Only trackIds are persisted into the snapshot, so the full
                // artwork pass would be wasted I/O.
                let evaluated = (try? await dbManager.getTracksForSmartPlaylist(
                    playlist,
                    populateArtwork: false
                )) ?? []
                try await dbManager.saveSmartPlaylistSnapshot(playlistId: playlist.id, tracks: evaluated)
            }

            // Load contents into memory (criteria for auto, snapshot for frozen).
            await loadSmartPlaylistTracks(playlist)
        } catch {
            Logger.error("Failed to persist smart playlist '\(playlist.name)': \(error)")
        }
    }

    // MARK: - Loading

    /// Load tracks for a single smart playlist on-demand. Rows are list rows:
    /// the display-size artwork pass is skipped. Only the first four album
    /// thumbnails are filled for a possible header mosaic; visible rows load
    /// their own thumbnails. `nonisolated`: the query and row decoding stay
    /// off the main actor.
    nonisolated func loadSmartPlaylistTracks(_ playlist: Playlist) async {
        guard playlist.type == .smart else { return }
        while !Task.isCancelled {
            let state = await MainActor.run {
                nextSmartPlaylistLoad(playlist)
            }
            guard let task = state.task else { return }
            await task.value
            let shouldRetry = await MainActor.run {
                relocationEpoch != state.epoch
                    && (playlists.first { $0.id == playlist.id }?.tracks.isEmpty == true)
            }
            if !shouldRetry { return }
        }
    }

    private func nextSmartPlaylistLoad(_ playlist: Playlist) -> (task: Task<Void, Never>?, epoch: UInt64) {
        if let pending = smartPlaylistLoads[playlist.id] {
            return (pending, relocationEpoch)
        }
        guard let database = libraryManager?.databaseManager else {
            return (nil, relocationEpoch)
        }
        let expectedEpoch = relocationEpoch
        let task = Task { @MainActor in
            let tracks = await Task.detached(priority: .userInitiated) {
                await Self.fetchSmartPlaylistTracks(playlist, using: database)
            }.value
            guard !Task.isCancelled, relocationEpoch == expectedEpoch else {
                if relocationEpoch == expectedEpoch {
                    smartPlaylistLoads[playlist.id] = nil
                }
                return
            }
            if let tracks, let index = playlists.firstIndex(where: { $0.id == playlist.id }),
               playlists[index].dateModified == playlist.dateModified {
                playlists[index].tracks = tracks
                playlists[index].trackCount = tracks.count
            }
            smartPlaylistLoads[playlist.id] = nil
        }
        smartPlaylistLoads[playlist.id] = task
        return (task, expectedEpoch)
    }

    nonisolated private static func fetchSmartPlaylistTracks(
        _ playlist: Playlist,
        using database: DatabaseManager
    ) async -> [Track]? {
        do {
            var rows: [Track]
            if playlist.smartCriteria?.autoUpdate ?? true {
                rows = try await database.getTracksForSmartPlaylist(playlist, populateArtwork: false)
            } else {
                rows = database.loadTracksForPlaylist(playlist.id, populateArtwork: false)
            }
            database.populateAlbumArtworkThumbnailsForTracks(&rows, limit: 4)
            return rows
        } catch {
            Logger.error("Failed to load tracks for smart playlist '\(playlist.name)': \(error)")
            return nil
        }
    }

    // MARK: - Library-Change Refresh

    /// Refresh smart playlists after the library changes.
    ///
    /// Scales to many playlists by avoiding eager track/artwork materialization:
    /// - Frozen playlists are skipped entirely (they never re-evaluate).
    /// - "Hot" playlists (already loaded because the user viewed them) get a full in-place
    ///   refresh so an open detail view stays current.
    /// - "Cold" playlists only get a cheap count update; their tracks reload lazily when next
    ///   viewed via `loadSmartPlaylistTracks`.
    func updateSmartPlaylists() {
        guard let dbManager = libraryManager?.databaseManager else { return }

        let autoSmart = playlists.filter { $0.type == .smart && ($0.smartCriteria?.autoUpdate ?? true) }
        guard !autoSmart.isEmpty else { return }

        let cold = autoSmart.filter { $0.tracks.isEmpty }
        let hot = autoSmart.filter { !$0.tracks.isEmpty }
        Logger.info("Refreshing smart playlists after library change (\(cold.count) cold, \(hot.count) hot)")

        smartPlaylistRefreshTask?.cancel()
        let expectedEpoch = relocationEpoch
        smartPlaylistRefreshTask = Task {
            await refreshColdSmartPlaylists(cold, using: dbManager, expectedEpoch: expectedEpoch)
            await refreshHotSmartPlaylists(hot, using: dbManager, expectedEpoch: expectedEpoch)
        }
    }

    private func refreshColdSmartPlaylists(
        _ cold: [Playlist],
        using dbManager: DatabaseManager,
        expectedEpoch: UInt64
    ) async {
        guard !cold.isEmpty else { return }
        let counts = await dbManager.getSmartPlaylistTrackCounts(cold)
        guard !Task.isCancelled, relocationEpoch == expectedEpoch else { return }
        for (id, count) in counts {
            if let index = playlists.firstIndex(where: { $0.id == id }) {
                playlists[index].trackCount = count
            }
        }
    }

    private func refreshHotSmartPlaylists(
        _ hot: [Playlist],
        using dbManager: DatabaseManager,
        expectedEpoch: UInt64
    ) async {
        // List rows never read the display-size BLOB: thumbnails only, mirroring loadSmartPlaylistTracks.
        for playlist in hot {
            guard !Task.isCancelled, relocationEpoch == expectedEpoch else { return }
            var loaded = (try? await dbManager.getTracksForSmartPlaylist(
                playlist,
                populateArtwork: false
            )) ?? []
            guard !Task.isCancelled, relocationEpoch == expectedEpoch else { return }
            dbManager.populateAlbumArtworkThumbnailsForTracks(&loaded, limit: 4)
            if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
                playlists[index].tracks = loaded
                playlists[index].trackCount = loaded.count
            }
        }
    }
}
