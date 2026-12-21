//
// LibraryManager class extension
//
// This extension contains methods for loading music files in the library,
// the methods internally also use DatabaseManager methods to work with database.
//

import Foundation

extension LibraryManager {
    nonisolated internal static func resolveAllLibraryFolders(
        _ dbFolders: [Folder],
        context: FolderResolutionContext
    ) async -> [FolderResolutionOutcome] {
        var outcomes: [FolderResolutionOutcome] = []
        outcomes.reserveCapacity(dbFolders.count)
        for folder in dbFolders {
            guard !Task.isCancelled else { return outcomes }
            outcomes.append(resolveLibraryFolder(folder, context: context))
        }
        return outcomes
    }

    func loadMusicLibrary() {
        Logger.info("Loading music library from database...")
        let dbFolders = databaseManager.getAllFolders()

        let previousTask = folderAccessResolutionTask
        previousTask?.cancel()
        let expectedGeneration = securityScopedFolderStore.advanceLoadGeneration()
        applyLoadedFolders(dbFolders)
        scheduleFolderAccessResolution(
            previousTask: previousTask,
            expectedGeneration: expectedGeneration,
            initialFolders: dbFolders
        )

        if let coordinator = AppCoordinator.shared {
            coordinator.playlistManager.updateSmartPlaylists()
            coordinator.handleLibraryChanged()
        }
        refreshEntities()
    }

    /// Awaits the latest folder-access resolution pass, looping if a re-entrant
    /// `loadMusicLibrary()` replaces `folderAccessResolutionTask` mid-await.
    func awaitFolderAccessResolution() async {
        while let task = folderAccessResolutionTask {
            let currentID = folderAccessResolutionID
            await task.value
            if folderAccessResolutionID == currentID {
                return
            }
        }
    }

    private func scheduleFolderAccessResolution(
        previousTask: Task<Void, Never>?,
        expectedGeneration: UInt64,
        initialFolders: [Folder]
    ) {
        folderAccessResolutionID &+= 1
        let currentID = folderAccessResolutionID
        if initialFolders.isEmpty && previousTask == nil {
            folderAccessResolutionTask = nil
            return
        }

        let context = FolderResolutionContext(
            databaseManager: databaseManager,
            securityScopedFolderStore: securityScopedFolderStore,
            expectedGeneration: expectedGeneration
        )
        folderAccessResolutionTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            await self?.runFolderAccessResolution(
                currentID: currentID, previousTask: previousTask, context: context, initialFolders: initialFolders
            )
        }
    }

    private func runFolderAccessResolution(
        currentID: UInt64,
        previousTask: Task<Void, Never>?,
        context: FolderResolutionContext,
        initialFolders: [Folder]
    ) async {
        defer {
            if folderAccessResolutionID == currentID {
                folderAccessResolutionTask = nil
            }
        }
        // Serialize behind any previous pass so two concurrent loads cannot race `relocateFolder`.
        await previousTask?.value
        guard !Task.isCancelled, folderAccessResolutionID == currentID else { return }
        let freshFolders = previousTask == nil ? initialFolders : context.databaseManager.getAllFolders()
        guard !freshFolders.isEmpty else { return }
        let outcomes = await Self.resolveAllLibraryFolders(freshFolders, context: context)
        await onDidResolveFoldersForTesting?()
        guard !Task.isCancelled, folderAccessResolutionID == currentID else {
            recordCancelledRelocationsIfNeeded(from: outcomes)
            return
        }
        applyFolderResolutionOutcomes(outcomes)
    }

    private func recordCancelledRelocationsIfNeeded(from outcomes: [FolderResolutionOutcome]) {
        let relocatedByCancelledTask = outcomes.compactMap(\.relocatedName)
        guard !relocatedByCancelledTask.isEmpty else { return }
        hasPendingRelocationInvalidation = true
        pendingRelocatedFolderNames.append(contentsOf: relocatedByCancelledTask)
    }

    private func applyFolderResolutionOutcomes(_ outcomes: [FolderResolutionOutcome]) {
        let activeIDs = Set(folders.compactMap(\.id))
        let previousPathsByID = folderPathsByID(folders)
        var resolvedFolders: [Folder] = []
        var bookmarkUpdates: [BookmarkUpdate] = []
        var relocatedFolderNames: [String] = []

        for outcome in outcomes {
            if let folderId = outcome.folder.id, !activeIDs.contains(folderId) {
                releaseSecurityScopedAccess { $0 == folderId }
                continue
            }
            resolvedFolders.append(outcome.folder)
            if let update = outcome.bookmarkUpdate { bookmarkUpdates.append(update) }
            if let relocated = outcome.relocatedName { relocatedFolderNames.append(relocated) }
            if let failedName = outcome.failedRelocationName {
                NotificationManager.shared.addMessage(
                    .error,
                    String(localized: "Could not update the location of '\(failedName)'")
                )
            }
        }

        let hasPathDelta = hasFolderPathDelta(previousPathsByID: previousPathsByID, resolved: resolvedFolders)
        if activeIDs == Set(resolvedFolders.compactMap(\.id)) {
            folders = resolvedFolders
        }
        finalizeFolderResolution(
            relocatedFolderNames: relocatedFolderNames,
            hasPathDelta: hasPathDelta,
            bookmarkUpdates: bookmarkUpdates
        )
    }

    private func folderPathsByID(_ list: [Folder]) -> [Int64: String] {
        Dictionary(
            uniqueKeysWithValues: list.compactMap { folder in
                folder.id.map { ($0, folder.url.standardizedFileURL.path) }
            }
        )
    }

    private func hasFolderPathDelta(previousPathsByID: [Int64: String], resolved: [Folder]) -> Bool {
        resolved.contains { folder in
            guard let id = folder.id, let oldPath = previousPathsByID[id] else { return false }
            return oldPath != folder.url.standardizedFileURL.path
        }
    }

    private func finalizeFolderResolution(
        relocatedFolderNames: [String],
        hasPathDelta: Bool,
        bookmarkUpdates: [BookmarkUpdate]
    ) {
        let allRelocatedNames = pendingRelocatedFolderNames + relocatedFolderNames
        let needsInvalidation = !allRelocatedNames.isEmpty || hasPathDelta || hasPendingRelocationInvalidation
        hasPendingRelocationInvalidation = false
        pendingRelocatedFolderNames.removeAll()
        notifyRelocatedFolders(allRelocatedNames)
        if needsInvalidation {
            invalidateCachesAfterRelocation()
        }
        persistBookmarkUpdates(bookmarkUpdates)
    }

    private func invalidateCachesAfterRelocation() {
        tracks = []
        libraryRevision += 1
        let shouldReloadDiscover = !discoverTracks.isEmpty || discoverLoadTask != nil
        discoverLoadTask?.cancel()
        discoverLoadTask = nil
        if shouldReloadDiscover {
            discoverTracks = []
            Task { await loadDiscoverTracks() }
        }
        refreshLibraryCategories()
        updateSearchResults()
        refreshEntities()
        if let playlistManager = AppCoordinator.shared?.playlistManager {
            playlistManager.reconcileRelocatedTracks(reloadingInterruptedLoads: true)
            playlistManager.updateSmartPlaylists()
        }
        NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
    }

    private func applyLoadedFolders(_ resolvedFolders: [Folder]) {
        folders = resolvedFolders
        let keptFolderIDs = Set(resolvedFolders.compactMap(\.id))
        releaseSecurityScopedAccess { !keptFolderIDs.contains($0) }
        tracks = []
        libraryRevision += 1

        if launchWorkStarted {
            loadLibraryCategories()
        }
        updateSearchResults()
        Logger.info("Loaded \(folders.count) folders from database")
    }

    private func notifyRelocatedFolders(_ relocatedFolderNames: [String]) {
        guard !relocatedFolderNames.isEmpty else { return }
        let message = relocatedFolderNames.count == 1
            ? String(localized: "Updated the location of '\(relocatedFolderNames[0])'")
            : String(localized: "Updated the locations of \(relocatedFolderNames.count) music folders")
        NotificationManager.shared.addMessage(.info, message)
    }

    private func persistBookmarkUpdates(_ bookmarkUpdates: [BookmarkUpdate]) {
        guard !bookmarkUpdates.isEmpty else { return }
        Task {
            for update in bookmarkUpdates {
                do {
                    try await databaseManager.updateFolderBookmark(
                        update.folderId,
                        expectedPath: update.path,
                        bookmarkData: update.data
                    )
                } catch {
                    Logger.error("Failed to persist refreshed bookmark for folder ID \(update.folderId): \(error)")
                }
            }
        }
    }

    /// Reloads the entity summaries and counts off the main thread. The
    /// summaries carry no artwork: visible tiles fetch one thumbnail at a time
    /// instead of the whole library's BLOBs (hundreds of MB) living in memory.
    func refreshEntities() {
        let dbManager = databaseManager
        Task { @MainActor [weak self] in
            let entityTask = Task.detached(priority: .userInitiated) {
                (dbManager.getArtistEntities(), dbManager.getAlbumEntities(), dbManager.getArtistNamesByRole())
            }
            let countTask = Task.detached(priority: .userInitiated) {
                (dbManager.getTotalTrackCount(), dbManager.getArtistCount(), dbManager.getAlbumCount())
            }

            let counts = await countTask.value
            guard let self else { return }
            self.applyTotalCounts(tracks: counts.0, artists: counts.1, albums: counts.2)
            // Playback restoration needs these counts; announcing earlier can
            // leave it waiting forever after the initial notification is missed.
            NotificationCenter.default.post(name: NSNotification.Name("LibraryDidLoad"), object: self)

            let loaded = await entityTask.value
            self.applyLoadedEntities(artists: loaded.0, albums: loaded.1, artistNames: loaded.2)
        }
    }

    private func applyLoadedEntities(
        artists: [ArtistEntity],
        albums: [AlbumEntity],
        artistNames: [String: [String: String]]?
    ) {
        entitiesRevision += 1
        artistEntities = artists
        albumEntities = albums
        if let artistNames {
            ArtistParser.setLibraryArtists(artistNames)
        }
        entitiesLoaded = true
        NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
        Logger.info("Refreshed entities: \(artists.count) artists and \(albums.count) albums")
    }

    /// Refresh in-memory state affected by the hide-duplicates setting (category cache,
    /// totals, the All Tracks cache), then notify views to re-fetch. The cached lists are
    /// load-once, so they must be invalidated rather than re-requested.
    func reloadForDuplicateVisibilityChange() {
        refreshLibraryCategories()
        updateTotalCounts()
        Task {
            tracks = await Task.detached { self.databaseManager.getAllTracks() }.value
            libraryRevision += 1
            updateSearchResults()
            NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
        }
    }
}
