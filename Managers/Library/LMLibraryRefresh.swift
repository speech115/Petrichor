import Foundation

private actor RefreshErrorTracker {
    private var hasErrors = false
    private var errorFolders: [String] = []
    private var successFolders: [String] = []

    func setError(folder: String) {
        hasErrors = true
        errorFolders.append(folder)
    }

    func setSuccess(folder: String) {
        successFolders.append(folder)
    }

    func getHasErrors() -> Bool { hasErrors }
    func getErrorFolders() -> [String] { errorFolders }
    func getSuccessFolders() -> [String] { successFolders }
}

extension LibraryManager {
    func refreshLibrary(hardRefresh: Bool = false) {
        Logger.info("Refreshing library...")
        let errorTracker = RefreshErrorTracker()

        Task {
            let refreshPlan = await determineFoldersToRefresh(hardRefresh: hardRefresh)
            for folderName in refreshPlan.unavailableFolderNames {
                await errorTracker.setError(folder: folderName)
            }

            if refreshPlan.folders.isEmpty {
                await handleEmptyRefreshPlan(unavailableFolderNames: refreshPlan.unavailableFolderNames)
                return
            }

            await executeFolderRefreshes(
                refreshPlan.folders,
                hardRefresh: hardRefresh,
                errorTracker: errorTracker
            )
        }
    }

    /// Silent incremental refresh used by automatic macOS reconciliation.
    /// Returns `true` when at least one changed folder was scanned.
    @discardableResult
    internal func refreshChangedFoldersIfNeeded() async -> Bool {
        let refreshPlan = await determineFoldersToRefresh(hardRefresh: false)
        guard !refreshPlan.folders.isEmpty else { return false }
        await executeFolderRefreshes(
            refreshPlan.folders,
            hardRefresh: false,
            errorTracker: RefreshErrorTracker()
        )
        return true
    }

    private func handleEmptyRefreshPlan(unavailableFolderNames: [String]) async {
        Logger.info("No folders need refreshing")
        if !unavailableFolderNames.isEmpty {
            await MainActor.run {
                let message = unavailableFolderNames.count == 1
                    ? String(localized: "Failed to refresh folder '\(unavailableFolderNames[0])'")
                    : String(localized: "Failed to refresh \(unavailableFolderNames.count) folders")
                NotificationManager.shared.addMessage(.error, message)
            }
        }
        // Retry missing artist info: it's independent of track changes,
        // and this is the manual-refresh resume path for the offline breaker.
        await MainActor.run {
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
        }
    }

    private func executeFolderRefreshes(
        _ foldersToRefresh: [Folder],
        hardRefresh: Bool,
        errorTracker: RefreshErrorTracker
    ) async {
        Logger.info("Will refresh \(foldersToRefresh.count) of \(folders.count) folders")
        await MainActor.run {
            NotificationManager.shared.startActivity(String(localized: "Refreshing \(foldersToRefresh.count) folders..."))
        }

        let totalFiles = await countTotalFiles(in: foldersToRefresh)
        let globalScanState = GlobalScanState(totalFiles: totalFiles)
        await MainActor.run {
            NotificationManager.shared.updateActivityProgress(
                current: 0,
                total: totalFiles,
                detail: totalFiles > 0 ? String(localized: "0 of \(totalFiles) files") : String(localized: "Preparing files...")
            )
        }

        await runFolderScans(foldersToRefresh, hardRefresh: hardRefresh, globalScanState: globalScanState, errorTracker: errorTracker)

        Logger.info("Detecting and marking duplicate tracks")
        await databaseManager.detectAndMarkDuplicates()
        await finishLibraryRefresh(errorTracker: errorTracker)
    }

    private func countTotalFiles(in foldersToRefresh: [Folder]) async -> Int {
        let isSlowFS = foldersToRefresh.first.map { FilesystemUtils.isSlowFilesystem(url: $0.url) } ?? false
        guard !isSlowFS else { return 0 }
        var countedFiles = 0
        for folder in foldersToRefresh {
            countedFiles += await databaseManager.countFilesInFolder(
                folder,
                supportedExtensions: AudioFormat.supportedExtensions
            )
        }
        return countedFiles
    }

    private func runFolderScans(
        _ foldersToRefresh: [Folder],
        hardRefresh: Bool,
        globalScanState: GlobalScanState,
        errorTracker: RefreshErrorTracker
    ) async {
        let group = DispatchGroup()
        for folder in foldersToRefresh {
            group.enter()
            await MainActor.run {
                databaseManager.refreshFolder(
                    folder,
                    hardRefresh: hardRefresh,
                    manageActivityIndicator: false,
                    globalScanState: globalScanState
                ) { result in
                    Task {
                        switch result {
                        case .success:
                            Logger.info("Successfully refreshed folder \(folder.name)")
                            await errorTracker.setSuccess(folder: folder.name)
                        case .failure(let error):
                            Logger.error("Failed to refresh folder \(folder.name): \(error)")
                            await errorTracker.setError(folder: folder.name)
                        }
                        group.leave()
                    }
                }
            }
        }
        await withCheckedContinuation { continuation in
            group.notify(queue: .main) {
                continuation.resume()
            }
        }
    }

    private func finishLibraryRefresh(errorTracker: RefreshErrorTracker) async {
        await MainActor.run {
            refreshLibraryCategories()
            loadMusicLibrary()
            updateSearchResults()
            updateTotalCounts()
            NotificationManager.shared.stopActivity()
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
        }

        let hasErrors = await errorTracker.getHasErrors()
        let errorFolders = await errorTracker.getErrorFolders()
        let refreshedFolders = await errorTracker.getSuccessFolders()
        await MainActor.run {
            postRefreshNotifications(refreshedFolders: refreshedFolders, errorFolders: errorFolders)
        }
        if hasErrors {
            Logger.warning("Library refresh completed with some errors")
        } else {
            Logger.info("Library refresh completed successfully")
        }
    }

    private func postRefreshNotifications(refreshedFolders: [String], errorFolders: [String]) {
        if !refreshedFolders.isEmpty {
            let message: String
            if refreshedFolders.count == 1 {
                message = String(localized: "Folder '\(refreshedFolders[0])' was refreshed for changes")
            } else if refreshedFolders.count <= 3 {
                message = String(localized: "Folders \(refreshedFolders.joined(separator: ", ")) were refreshed for changes")
            } else {
                message = String(localized: "\(refreshedFolders.count) folders were refreshed for changes")
            }
            NotificationManager.shared.addMessage(.info, message)
        }
        if !errorFolders.isEmpty {
            let message = errorFolders.count == 1
                ? String(localized: "Failed to refresh folder '\(errorFolders[0])'")
                : String(localized: "Failed to refresh \(errorFolders.count) folders")
            NotificationManager.shared.addMessage(.error, message)
        }
    }

    private func determineFoldersToRefresh(
        hardRefresh: Bool = false
    ) async -> (folders: [Folder], unavailableFolderNames: [String]) {
        var foldersToRefresh: [Folder] = []
        var unavailableFolderNames: [String] = []
        Logger.info("Starting folder refresh check (hardRefresh: \(hardRefresh))")

        for folder in folders {
            let scanFolder: Folder
            do {
                scanFolder = try await prepareFolderForScanning(folder)
            } catch {
                Logger.warning("Folder '\(folder.name)' is unavailable, skipping refresh: \(error)")
                unavailableFolderNames.append(folder.name)
                continue
            }
            if hardRefresh {
                foldersToRefresh.append(scanFolder)
            } else if await Self.folderChanged(scanFolder) {
                foldersToRefresh.append(scanFolder)
            }
        }

        Logger.info("Refresh check complete: \(foldersToRefresh.count)/\(folders.count) folders need refresh")
        return (foldersToRefresh, unavailableFolderNames)
    }

    /// Whether a folder changed since its last scan: its timestamp first, then
    /// its content hash. Anything that cannot be checked counts as changed.
    static func folderChanged(_ folder: Folder) async -> Bool {
        if FilesystemUtils.modificationTimestampChanged(for: folder.url, comparedTo: folder.dateUpdated) {
            Logger.info("Folder \(folder.name): Timestamp changed, marking for refresh")
            return true
        }
        Logger.info("Folder \(folder.name): Timestamp unchanged, checking content hash...")
        guard let storedHash = folder.shasumHash else {
            Logger.info("Folder \(folder.name): No hash stored, marking for refresh")
            return true
        }
        guard let currentHash = await FilesystemUtils.computeFolderHash(for: folder.url) else {
            Logger.warning("Folder \(folder.name): Hash calculation failed, marking for refresh")
            return true
        }
        if currentHash == storedHash {
            Logger.info("Folder \(folder.name): No changes detected, skipping")
        } else {
            Logger.info("Folder \(folder.name): Content changed (hash mismatch), marking for refresh")
        }
        return currentHash != storedHash
    }
}
