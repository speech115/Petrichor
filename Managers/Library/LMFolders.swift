//
// LibraryManager class extension
//
// This extension contains methods for folder management in the library,
// the methods internally also use DatabaseManager methods to work with database.
//

import Foundation

extension LibraryManager {
    /// Adds folders the user picked (the Mac's `AddFolderPanel`) to the library,
    /// each with a bookmark so access survives a relaunch.
    func addFolders(_ urls: [URL]) {
        var urlsToAdd: [URL] = []
        var bookmarkDataMap: [URL: Data] = [:]

        for url in urls {
            do {
                let bookmarkData = try url.bookmarkData(
                    options: LibraryPathStore.bookmarkCreationOptions,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                urlsToAdd.append(url)
                bookmarkDataMap[url] = bookmarkData
                Logger.info("Created bookmark for folder - \(url.lastPathComponent) at \(url.path)")
            } catch {
                Logger.error("Failed to create security bookmark for \(url.path): \(error)")
            }
        }

        guard !urlsToAdd.isEmpty else { return }
        databaseManager.addFolders(urlsToAdd, bookmarkDataMap: bookmarkDataMap) { [weak self] result in
            switch result {
            case .success(let dbFolders):
                Logger.info("Successfully added \(dbFolders.count) folders to database")
                self?.scheduleLibraryReload()
            case .failure(let error):
                Logger.error("Failed to add folders to database: \(error)")
            }
        }
    }

    func removeFolder(_ folder: Folder) {
        Logger.info("Removing folder: \(folder.name)")

        databaseManager.removeFolder(folder) { [weak self] result in
            guard let self else { return }
            NotificationManager.shared.stopActivity()

            switch result {
            case .success:
                Logger.info("Successfully removed folder: \(folder.name)")
                self.releaseSecurityScopedAccess { $0 == folder.id }
                self.folders.removeAll { $0.id == folder.id }
                self.refreshLibraryCategories()
                self.loadMusicLibrary()
            case .failure(let error):
                Logger.error("Failed to remove folder: \(error)")
                NotificationManager.shared.addMessage(.error, String(localized: "Failed to remove folder '\(folder.name)'"))
            }
        }
    }

    func refreshFolder(_ folder: Folder, hardRefresh: Bool = false) {
        Task { [weak self] in
            guard let self else { return }

            let scanFolder: Folder
            do {
                scanFolder = try await self.prepareFolderForScanning(folder)
            } catch {
                Logger.error("Cannot refresh folder \(folder.name): \(error)")
                await MainActor.run {
                    NotificationManager.shared.addMessage(
                        .error,
                        String(localized: "Folder '\(folder.name)' is currently unavailable")
                    )
                }
                return
            }

            await self.startFolderRefreshScan(scanFolder, hardRefresh: hardRefresh)
        }
    }

    private func startFolderRefreshScan(_ scanFolder: Folder, hardRefresh: Bool) async {
        await MainActor.run {
            NotificationManager.shared.startActivity(String(localized: "Refreshing \(scanFolder.name)..."))
        }

        let isSlowFS = FilesystemUtils.isSlowFilesystem(url: scanFolder.url)
        let totalFiles = isSlowFS
            ? 0
            : await databaseManager.countFilesInFolder(scanFolder, supportedExtensions: AudioFormat.supportedExtensions)
        let globalScanState = GlobalScanState(totalFiles: totalFiles)
        await updateFolderRefreshProgress(totalFiles: totalFiles)

        databaseManager.refreshFolder(
            scanFolder,
            hardRefresh: hardRefresh,
            manageActivityIndicator: false,
            globalScanState: globalScanState
        ) { result in
            NotificationManager.shared.stopActivity()
            switch result {
            case .success:
                Logger.info("Successfully refreshed folder \(scanFolder.name)")
                self.refreshLibraryCategories()
                self.loadMusicLibrary()
            case .failure(let error):
                Logger.error("Failed to refresh folder \(scanFolder.name): \(error)")
            }
        }
    }

    private func updateFolderRefreshProgress(totalFiles: Int) async {
        await MainActor.run {
            NotificationManager.shared.updateActivityProgress(
                current: 0,
                total: totalFiles,
                detail: totalFiles > 0 ? String(localized: "0 of \(totalFiles) files") : String(localized: "Preparing files...")
            )
        }
    }

    /// Applies the other device's journal (from the configured shared sync
    /// folder or the local `Sync/` fallback), then refreshes smart playlists
    /// and the queue so favorites and counts show without a full library reload.
    func applyPeerJournal() async {
        // A toggle made here but not yet on disk must count in the conflict check.
        await AppCoordinator.shared?.playbackJournal.flush()

        let summary: PlaybackJournalApplier.Summary? = PlaybackJournalFiles.withResolvedLocation { location in
            if location.isSharedFolder {
                try? FileManager.default.startDownloadingUbiquitousItem(at: location.inbox)
                return applyPeerJournalCoordinated(inboxURL: location.inbox, outboxURL: location.outbox)
            }
            guard FileManager.default.fileExists(atPath: location.inbox.path) else { return nil }
            return applyPeerJournalDirect(inboxURL: location.inbox, outboxURL: location.outbox)
        }

        guard let summary, summary.applied > 0 else { return }
        Logger.info("Applied \(summary.applied) journal events from the other device, \(summary.skipped) not found")
        AppCoordinator.shared?.playlistManager.updateSmartPlaylists()
        AppCoordinator.shared?.playlistManager.reconcileRelocatedTracks()
        libraryRevision += 1
    }

    private func applyPeerJournalCoordinated(
        inboxURL: URL,
        outboxURL: URL
    ) -> PlaybackJournalApplier.Summary? {
        var coordinationError: NSError?
        var result: PlaybackJournalApplier.Summary?
        NSFileCoordinator().coordinate(readingItemAt: inboxURL, options: [], error: &coordinationError) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { return }
            result = applyPeerJournalDirect(inboxURL: coordinatedURL, outboxURL: outboxURL)
        }
        if let coordinationError {
            Logger.error("Failed to coordinate read of peer journal: \(coordinationError)")
        }
        return result
    }

    private func applyPeerJournalDirect(
        inboxURL: URL,
        outboxURL: URL
    ) -> PlaybackJournalApplier.Summary? {
        do {
            return try PlaybackJournalApplier.apply(
                fileURL: inboxURL,
                localJournalURL: outboxURL,
                databaseManager: databaseManager
            )
        } catch {
            Logger.error("Failed to apply the other device's journal: \(error)")
            return nil
        }
    }

    func optimizeDatabase() {
        let sizeBefore = DatabaseFactory.databaseFileSize() ?? 0
        performDatabaseOptimization(sizeBefore: sizeBefore, context: "optimization")
    }

    // MARK: - Private Helpers

    private func performDatabaseOptimization(sizeBefore: Int64, context: String) {
        Task {
            do {
                try await databaseManager.cleanupOrphanedData()
                try await databaseManager.vacuumDatabase()
                try await databaseManager.analyzeDatabase()

                let sizeAfter = DatabaseFactory.databaseFileSize() ?? 0
                let spaceSaved = max(0, sizeBefore - sizeAfter)
                Logger.info("Database \(context) completed")

                await MainActor.run {
                    self.notifyOptimizationCompleted(spaceSaved: spaceSaved)
                }
            } catch {
                Logger.error("Database \(context) failed: \(error)")
                await MainActor.run {
                    NotificationManager.shared.addMessage(.error, String(localized: "Database optimization failed"))
                }
            }
        }
    }

    private func notifyOptimizationCompleted(spaceSaved: Int64) {
        refreshEntities()
        updateTotalCounts()

        if spaceSaved > 0 {
            let savedMB = Double(spaceSaved) / (1024.0 * 1024.0)
            NotificationManager.shared.addMessage(
                .info,
                String(localized: "Database optimization completed - reclaimed \(String(format: "%.1f", savedMB)) MB")
            )
        } else {
            NotificationManager.shared.addMessage(.info, String(localized: "Database optimization completed"))
        }
    }
}
