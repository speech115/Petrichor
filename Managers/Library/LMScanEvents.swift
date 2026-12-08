import Foundation

extension LibraryManager {
    /// Debounced library reload to coalesce rapid completion events
    func scheduleLibraryReload(delay: TimeInterval = 0.3) {
        pendingLibraryReload?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshLibraryCategories()
            self.loadMusicLibrary()
            self.updateTotalCounts()
        }
        pendingLibraryReload = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// Check if we've reached the track threshold during initial onboarding scan
    func checkInitialScanThreshold() {
        guard isInitialOnboardingScan, !hasReachedInitialScanThreshold else { return }

        updateTotalCounts(notify: false)
        let currentCount = totalTrackCount
        guard currentCount >= Self.initialScanTrackThreshold else { return }

        Logger.info("Initial scan threshold reached: \(currentCount) tracks")
        hasReachedInitialScanThreshold = true
        // Refresh library data so UI can populate (debounced to coalesce with scan completion)
        scheduleLibraryReload()
        Task { await refreshDiscoverTracks() }
    }

    @objc
    func handleInitialScanStarted() {
        DispatchQueue.main.async {
            self.isInitialOnboardingScan = true
            self.hasReachedInitialScanThreshold = false
            Logger.info("Initial onboarding scan started")
        }
    }

    @objc
    func handleCheckInitialScanThreshold() {
        DispatchQueue.main.async {
            let now = Date()
            guard now.timeIntervalSince(self.lastThresholdCheckTime) >= 1 else {
                return
            }
            self.lastThresholdCheckTime = now
            self.checkInitialScanThreshold()
        }
    }

    @objc
    func handleInitialScanCompleted() {
        DispatchQueue.main.async {
            // Only process if we were actually in an initial scan
            guard self.isInitialOnboardingScan else { return }

            self.isInitialOnboardingScan = false
            self.hasReachedInitialScanThreshold = false

            // Debounced final refresh of all data
            self.scheduleLibraryReload()
            Logger.info("Initial scan completed, library fully loaded")

            // Fetch artist images after scan
            ArtistBioManager.shared.fetchMissingArtistImages(using: self)
        }
    }

    @objc
    func handleFoldersAddedToDatabase() {
        DispatchQueue.main.async {
            // Immediately load folders so UI knows folders exist
            self.folders = self.databaseManager.getAllFolders()
            Logger.info("Folders loaded immediately after database insert: \(self.folders.count) folders")
        }
    }
}
