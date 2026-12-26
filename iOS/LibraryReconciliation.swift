//
// LibraryManager class extension (iOS)
//
// iOS-side reconciliation: the library *is* the app's own `Documents`
// folder. Background reconciliation on launch/foreground, the forced
// rescan, and the M3U playlist auto-import all live here — in the iOS
// target's file, not in a platform branch of the shared LMFolders.
//

import Foundation
import notify

extension LibraryManager {
    /// Fire-and-forget launch reconciliation for the iOS entry point. The
    /// library *is* the app's own `Documents` folder — there is no picker
    /// step, so it has to be registered on every launch rather than through
    /// user action. The coordinator captured `hadFoldersAtStartup` before this
    /// runs, and `reconcileLibrary()` re-registers the same folder row plus the
    /// `.initialScanStarted`/`.foldersAddedToDatabase` notifications the
    /// manager already observes are what bring newly-copied tracks into view —
    /// so this must not block startup. Reconciliation skips the full scan when
    /// the library already exists and the file set has not changed.
    func reconcileInBackground() {
        Task(priority: .utility) {
            do {
                try await reconcileLibrary()
            } catch {
                Logger.error("Failed to reconcile the iOS documents library: \(error)")
            }
        }
    }

    /// iOS entry point: background reconciliation of the database against the
    /// `Documents` folder. Called on app launch and on return from background;
    /// the Settings "Rescan Library" button stays a forced full scan via
    /// `scanLibraryRoot()`.
    ///
    /// A full scan with progress runs only when the library does not exist yet
    /// (first launch: `Documents` is not even registered as a folder), or when
    /// the cheap change check (`changedLibraryFiles`) fails or finds more than
    /// `incrementalScanLimit` files. Fewer changes are read on their own.
    /// Without changes nothing happens: no artwork reads, no post-scan steps.
    /// Files gone from disk are not a change — the database keeps their rows on
    /// purpose (ADR-0001).
    ///
    /// The other device's journal is applied last, once the files it may
    /// name are in the database.
    ///
    /// M3U playlists in `Documents/Petrichor-Playlists` are auto-imported on
    /// every reconciliation: the scan above only looks at audio files, so a
    /// playlist edit must be checked on its own, against the mtimes remembered
    /// from the last import (ADR-0002).
    ///
    /// A trigger that arrives while a reconciliation runs is not dropped: it
    /// waits for one follow-up pass (I-5.2, D-4), since the running one may
    /// have checked `Documents` before the change it is about.
    static let foregroundReconciliationCooldown: Duration = .seconds(30)

    func shouldReconcileAfterForeground(
        cooldown: Duration = foregroundReconciliationCooldown,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let lastCompleted = lastReconciliationCompletedAt else { return true }
        return lastCompleted.duration(to: now) >= cooldown
    }

    @discardableResult
    func reconcileAfterForegroundIfNeeded(
        cooldown: Duration = foregroundReconciliationCooldown,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        reconcile: (@MainActor @Sendable () async throws -> Void)? = nil
    ) async throws -> Bool {
        // Only apply the cooldown when idle; an active reconciliation or manual
        // root scan/import may have already enumerated Documents, so let
        // CoalescingRunner coalesce a foreground return into one follow-up pass (I-5.2).
        let isBusy = reconciliationRunner.isRunning || rootScanRunner.isRunning
        if !isBusy, !shouldReconcileAfterForeground(cooldown: cooldown, now: now()) {
            Logger.info("Skipping foreground reconciliation within cooldown")
            return false
        }
        if let reconcile {
            try await reconciliationRunner.run { [weak self] in
                try await reconcile()
                self?.lastReconciliationCompletedAt = now()
            }
        } else {
            try await reconcileLibrary(now: now)
        }
        return true
    }

    func reconcileLibrary() async throws {
        try await reconcileLibrary { .now }
    }

    private func reconcileLibrary(now: @escaping @Sendable () -> ContinuousClock.Instant) async throws {
        try await reconciliationRunner.run { [weak self] in
            try await self?.performReconciliation(now: now)
        }
    }

    private func performReconciliation(now: @escaping @Sendable () -> ContinuousClock.Instant) async throws {
        do {
            try await runRootScan()
        } catch {
            await applyPeerJournal()
            throw error
        }

        await importLibraryPlaylistsIfNeeded()
        // After the scan: the Mac pushes new files and the journal that
        // played them together, and an event that finds no track is
        // skipped behind the cursor for good (I-7.3, D-8).
        await applyPeerJournal()
        // Stamp cooldown at actual completion (after scan, playlists, and peer journal).
        lastReconciliationCompletedAt = now()
        // The system search index is kept in step from `scanLibraryRoot()`
        // (the root scan's scheduling call sites): a launch whose contents did
        // not change never scans, and never needs a resync.
    }

    /// iOS entry point: the library *is* the app's own `Documents` folder, so
    /// there is nothing to pick and no security-scoped bookmark to create.
    ///
    /// Registers `LibraryPathStore.libraryRoot` as the library's (only) folder
    /// and scans it, reusing the same `addFoldersAsync` → `scanFoldersForTracks`
    /// pipeline every other folder goes through — deduplication, metadata
    /// extraction, and the keep-rows-for-missing-files invariant (ADR-0001)
    /// all come for free. Calling this again (e.g. after the user copies more
    /// files into Documents via Finder/Files) re-registers the same folder row
    /// and rescans it.
    ///
    /// Progress is *not* reported through a callback: `scanFoldersForTracks`
    /// already publishes it through `databaseManager.scanActivity`
    /// (`isScanning` / `scanStatusMessage`, both `@Published` on the
    /// main-actor observation object) and through
    /// `NotificationManager.shared`'s activity tray, so adding a parallel
    /// progress mechanism here would just be a second, redundant channel.
    ///
    /// One scan at a time. A request that arrives mid-scan (Rescan, a file
    /// import) waits for one follow-up scan instead of returning at once: the
    /// running scan may have listed the folder before the new files landed
    /// (I-5.2, D-4).
    func scanLibraryRoot() async throws {
        needsFullRootScan = true
        try await runRootScan()
    }

    /// The single entry to the library root's scans: whichever caller's pass
    /// runs, `needsFullRootScan` decides whether it walks everything.
    private func runRootScan() async throws {
        try await rootScanRunner.run { [weak self] in
            try await self?.scanRootAsNeeded()
        }
    }

    private static let incrementalScanLimit = 200

    private func scanRootAsNeeded() async throws {
        let isFullScanRequested = needsFullRootScan
        needsFullRootScan = false
        guard !isFullScanRequested,
              let folder = databaseManager.getAllFolders().first,
              let changed = await databaseManager.changedLibraryFiles(in: LibraryPathStore.libraryRoot),
              changed.count <= Self.incrementalScanLimit
        else {
            try await performRootScan()
            return
        }
        guard !changed.isEmpty else {
            Logger.info("Library contents unchanged, skipping reconciliation")
            return
        }
        try await databaseManager.scanChangedFiles(changed, in: folder)
        scheduleLibraryReload()
        SpotlightIndexer.scheduleSync(with: databaseManager)
    }

    /// Whether a scan of the library root is in flight.
    var isScanningLibraryRoot: Bool { rootScanRunner.isRunning }

    private func performRootScan() async throws {
        let root = LibraryPathStore.libraryRoot
        let folders = try await databaseManager.addFoldersAsync([root], bookmarkDataMap: [:])
        guard !folders.isEmpty else { return }
        await MainActor.run {
            self.lastReconciliationCompletedAt = .now
            self.scheduleLibraryReload()
        }
        // Both `reconcileLibrary()`
        // (which calls this method) and the Settings "Rescan Library" button
        // (which calls it directly) land here, so a resync always follows a
        // real scan and never a no-change launch.
        SpotlightIndexer.scheduleSync(with: databaseManager)
    }

    // MARK: - External Changes

    /// Posted by the Mac's sync script (`devicectl device notification post`)
    /// once it has copied new files in, so an open app shows them right away
    /// instead of on its next return to foreground.
    private static let externalChangeNotification = "org.Petrichor.libraryDidChangeExternally"

    func observeExternalLibraryChanges() {
        var token = NOTIFY_TOKEN_INVALID
        notify_register_dispatch(Self.externalChangeNotification, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated {
                Logger.info("Library changed externally, reconciling")
                self?.reconcileInBackground()
            }
        }
    }

    // MARK: - M3U Playlist Auto-Import

    private static let m3uImportMtimesKey = "m3uImportMtimes"

    /// iOS entry point: import M3U playlists from `Documents/Petrichor-Playlists`
    /// that are new or changed since the last import, running inside
    /// `reconcileLibrary()`. Each file's mtime is remembered in UserDefaults
    /// (same style as `LMDiscover`); unchanged files are skipped, changed files
    /// update the existing playlist with the same name, and a deleted M3U leaves
    /// its playlist alone (ADR-0002). Smart playlists are never touched.
    func importLibraryPlaylistsIfNeeded() async {
        let playlistsDirectory = LibraryPathStore.libraryRoot
            .appendingPathComponent("Petrichor-Playlists", isDirectory: true)
        var importedMtimes = userDefaults.dictionary(forKey: Self.m3uImportMtimesKey)
            as? [String: TimeInterval] ?? [:]

        let changedFiles = changedM3UFiles(in: playlistsDirectory, importedMtimes: importedMtimes)
        guard !changedFiles.isEmpty else { return }
        Logger.info("Found \(changedFiles.count) new or changed M3U playlist file(s), importing")

        guard let playlistManager = AppCoordinator.shared?.playlistManager else { return }
        let result = await playlistManager.importPlaylists(
            from: changedFiles.map(\.url),
            replacingExisting: true
        )

        // Remember the mtime only when the file was actually processed: a file
        // that failed to match any track keeps its old mtime and is retried on
        // the next reconciliation.
        for (entry, single) in zip(changedFiles, result.results) where !single.isCompleteFailure {
            importedMtimes[entry.url.lastPathComponent] = entry.mtime
        }
        userDefaults.set(importedMtimes, forKey: Self.m3uImportMtimesKey)
    }

    private func changedM3UFiles(
        in playlistsDirectory: URL,
        importedMtimes: [String: TimeInterval]
    ) -> [(url: URL, mtime: TimeInterval)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: playlistsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let m3uFiles = files.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "m3u" || ext == "m3u8"
        }

        return m3uFiles.compactMap { file in
            let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            let lastImported = importedMtimes[file.lastPathComponent]
            // Same tolerance as `changedLibraryFiles` for filesystem clock jitter.
            let isChanged = lastImported == nil
                || abs((lastImported ?? 0) - mtime) > TimeConstants.filesystemMtimeTolerance
            return isChanged ? (file, mtime) : nil
        }
    }
}

extension LibraryManager {
    /// External picker URLs are copied into Documents; only the scan writes
    /// relative paths to the database. A separate directory avoids overwriting
    /// existing music with an identically named file.
    func importMusicFiles(_ urls: [URL]) async throws -> Int {
        let destination = LibraryPathStore.libraryRoot
            .appendingPathComponent("Imports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let skipped = try await Task.detached(priority: .utility) {
            try Self.copyMusicFiles(urls, to: destination)
        }.value
        try await scanLibraryRoot()
        return skipped
    }

    nonisolated static func copyMusicFiles(_ urls: [URL], to destination: URL) throws -> Int {
        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        var skipped = 0
        for url in urls {
            guard AudioFormat.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                skipped += 1
                continue
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try files.copyItem(at: url, to: destination.appendingPathComponent(url.lastPathComponent))
            } catch {
                skipped += 1
                Logger.error("Could not copy selected audio: \(error)")
            }
        }
        return skipped
    }
}
