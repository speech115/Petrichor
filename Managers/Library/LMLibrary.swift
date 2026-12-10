//
// LibraryManager class extension
//
// This extension contains methods for loading music files in the library,
// the methods internally also use DatabaseManager methods to work with database.
//

import Foundation

private struct BookmarkUpdate {
    let folderId: Int64
    let path: String
    let data: Data
}

private struct FolderResolutionOutcome {
    let folder: Folder
    let bookmarkUpdate: BookmarkUpdate?
    let relocatedName: String?
    let accessible: Bool
}

extension LibraryManager {
    func loadMusicLibrary() {
        Logger.info("Loading music library from database...")
        let dbFolders = databaseManager.getAllFolders()
        var resolvedFolders: [Folder] = []
        var bookmarkUpdates: [BookmarkUpdate] = []
        var relocatedFolderNames: [String] = []

        for folder in dbFolders {
            let outcome = resolveLibraryFolder(folder)
            resolvedFolders.append(outcome.folder)
            if let update = outcome.bookmarkUpdate { bookmarkUpdates.append(update) }
            if let relocated = outcome.relocatedName { relocatedFolderNames.append(relocated) }
        }

        notifyRelocatedFolders(relocatedFolderNames)
        applyLoadedFolders(resolvedFolders)
        persistBookmarkUpdates(bookmarkUpdates)

        if let coordinator = AppCoordinator.shared {
            coordinator.playlistManager.updateSmartPlaylists()
            coordinator.handleLibraryChanged()
        }
        refreshEntities()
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

    private func resolveLibraryFolder(_ folder: Folder) -> FolderResolutionOutcome {
        if let bookmarkData = folder.bookmarkData {
            if let outcome = resolveFolderWithBookmark(folder, bookmarkData: bookmarkData), outcome.accessible {
                return outcome
            }
        } else {
            // Expected on iOS, where the library folder needs no bookmark (`LibraryPathStore`).
            Logger.info("No bookmark data for \(folder.name)")
        }

        if FileManager.default.fileExists(atPath: folder.url.path) {
            return attemptFallbackBookmark(for: folder)
        }
        return FolderResolutionOutcome(folder: folder, bookmarkUpdate: nil, relocatedName: nil, accessible: false)
    }

    private func resolveFolderWithBookmark(_ folder: Folder, bookmarkData: Data) -> FolderResolutionOutcome? {
        do {
            let resolvedBookmark = try resolveBookmark(for: folder)
            let resolvedURL = resolvedBookmark.url
            guard retainSecurityScopedAccess(to: resolvedURL, for: folder) else {
                Logger.error("Failed to start accessing security scoped resource for \(folder.name)")
                return nil
            }
            return handleAccessibleBookmark(
                folder,
                bookmarkData: bookmarkData,
                resolvedURL: resolvedURL,
                isStale: resolvedBookmark.isStale
            )
        } catch {
            Logger.error("Failed to resolve bookmark for \(folder.name): \(error)")
            return nil
        }
    }

    private func handleAccessibleBookmark(
        _ folder: Folder,
        bookmarkData: Data,
        resolvedURL: URL,
        isStale: Bool
    ) -> FolderResolutionOutcome {
        let storedPath = folder.url.standardizedFileURL.path
        let resolvedPath = resolvedURL.standardizedFileURL.path

        if storedPath != resolvedPath {
            return relocateLoadedFolder(
                folder,
                bookmarkData: bookmarkData,
                resolvedURL: resolvedURL,
                storedPath: storedPath,
                resolvedPath: resolvedPath
            )
        }

        var effectiveFolder = folder
        var pendingUpdate: BookmarkUpdate?
        if isStale, let folderId = folder.id {
            if let refreshed = refreshStaleBookmark(for: folder, resolvedURL: resolvedURL, folderId: folderId) {
                effectiveFolder.bookmarkData = refreshed.data
                pendingUpdate = refreshed
            }
        }
        Logger.info("Successfully resolved bookmark for \(effectiveFolder.name)")
        return FolderResolutionOutcome(folder: effectiveFolder, bookmarkUpdate: pendingUpdate, relocatedName: nil, accessible: true)
    }

    private func relocateLoadedFolder(
        _ folder: Folder,
        bookmarkData: Data,
        resolvedURL: URL,
        storedPath: String,
        resolvedPath: String
    ) -> FolderResolutionOutcome {
        do {
            try validateFolderForScanning(resolvedURL, name: folder.name)
            let refreshedBookmark = (try? resolvedURL.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )) ?? bookmarkData
            let relocated = try databaseManager.relocateFolder(folder, to: resolvedURL, bookmarkData: refreshedBookmark)
            Logger.info("Relocated watched folder from \(storedPath) to \(resolvedPath)")
            Logger.info("Successfully resolved bookmark for \(relocated.name)")
            return FolderResolutionOutcome(folder: relocated, bookmarkUpdate: nil, relocatedName: relocated.name, accessible: true)
        } catch {
            releaseSecurityScopedAccess { $0 == folder.id }
            Logger.error("Failed to relocate watched folder from \(storedPath) to \(resolvedPath): \(error)")
            NotificationManager.shared.addMessage(
                .error,
                String(localized: "Could not update the location of '\(folder.name)'")
            )
            return FolderResolutionOutcome(folder: folder, bookmarkUpdate: nil, relocatedName: nil, accessible: true)
        }
    }

    private func refreshStaleBookmark(for folder: Folder, resolvedURL: URL, folderId: Int64) -> BookmarkUpdate? {
        do {
            let refreshed = try resolvedURL.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            return BookmarkUpdate(folderId: folderId, path: folder.url.path, data: refreshed)
        } catch {
            Logger.warning("Failed to refresh stale bookmark for \(folder.name): \(error)")
            return nil
        }
    }

    private func attemptFallbackBookmark(for folder: Folder) -> FolderResolutionOutcome {
        Logger.info("Attempting to create new bookmark for accessible folder \(folder.name)")
        requestICloudDownloadIfNeeded(for: folder)

        guard retainSecurityScopedAccess(to: folder.url, for: folder) else {
            return FolderResolutionOutcome(folder: folder, bookmarkUpdate: nil, relocatedName: nil, accessible: false)
        }
        do {
            let newBookmarkData = try folder.url.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            var updatedFolder = folder
            updatedFolder.bookmarkData = newBookmarkData
            let update = updatedFolder.id.map { BookmarkUpdate(folderId: $0, path: updatedFolder.url.path, data: newBookmarkData) }
            Logger.info("Created new bookmark for \(folder.name)")
            return FolderResolutionOutcome(folder: updatedFolder, bookmarkUpdate: update, relocatedName: nil, accessible: true)
        } catch {
            Logger.error("Failed to create new bookmark for \(folder.name): \(error)")
            return FolderResolutionOutcome(folder: folder, bookmarkUpdate: nil, relocatedName: nil, accessible: false)
        }
    }

    private func notifyRelocatedFolders(_ relocatedFolderNames: [String]) {
        guard !relocatedFolderNames.isEmpty else { return }
        AppCoordinator.shared?.playlistManager.reconcileRelocatedTracks()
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

    /// iCloud Drive folders may be cloud-only; ask the system to materialize them.
    private func requestICloudDownloadIfNeeded(for folder: Folder) {
        guard FileManager.default.isUbiquitousItem(at: folder.url) else { return }
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: folder.url)
            Logger.info("Requested iCloud download for \(folder.name)")
        } catch {
            Logger.error("Failed to request iCloud download for \(folder.name): \(error)")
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
