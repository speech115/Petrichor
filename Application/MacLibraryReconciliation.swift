//
// MacLibraryReconciliation
//
// macOS-side background reconciliation: checks registered library folders for
// new or modified audio files, auto-imports updated M3U playlists from each
// folder's `Petrichor-Sync` subdirectory, and applies the iOS peer journal.
//

import Foundation

extension LibraryManager {
    static let externalLibraryChangeNotification = Notification.Name("org.Petrichor.libraryDidChangeExternally")
    static let macSyncPlaylistsDirectoryName = "Petrichor-Sync"
    private static let macM3uImportMtimesKey = "macM3uImportMtimes"

    static func observeExternalLibraryChanges() -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: externalLibraryChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                AppCoordinator.shared?.libraryManager.reconcileMacLibraryInBackground()
            }
        }
    }

    /// Fire-and-forget macOS reconciliation triggered on launch, activation,
    /// or an external `DistributedNotificationCenter` notification.
    func reconcileMacLibraryInBackground() {
        Task(priority: .utility) { [weak self] in
            await self?.reconcileMacLibrary()
        }
    }

    /// Awaits pending startup bookmark/relocation resolution before starting
    /// macOS reconciliation so it never races with `relocateFolder`.
    func reconcileMacLibraryAfterFolderResolution() {
        Task(priority: .utility) { @MainActor [weak self] in
            await self?.awaitFolderAccessResolution()
            self?.reconcileMacLibraryInBackground()
        }
    }

    /// Serialized macOS reconciliation pass: incremental folder scan, M3U
    /// playlist sync from `<folder>/Petrichor-Sync`, and peer journal apply.
    func reconcileMacLibrary() async {
        try? await reconciliationRunner.run { [weak self] in
            await self?.performMacReconciliation()
        }
    }

    private func performMacReconciliation() async {
        _ = await refreshChangedFoldersIfNeeded()
        await importMacSyncPlaylistsIfNeeded()
        await applyPeerJournal()
    }

    /// Auto-imports `.m3u`/`.m3u8` files from `<folder>/Petrichor-Sync` whose
    /// modification time changed since the last import, replacing matching
    /// regular playlists in place without creating duplicates.
    func importMacSyncPlaylistsIfNeeded(
        playlistManager overrideManager: PlaylistManager? = nil,
        mtimesKey: String? = nil
    ) async {
        guard let playlistManager = overrideManager ?? AppCoordinator.shared?.playlistManager else {
            return
        }
        let resolvedMtimesKey = mtimesKey ?? Self.macM3uImportMtimesKey
        var importedMtimes = userDefaults.dictionary(forKey: resolvedMtimesKey) as? [String: TimeInterval] ?? [:]
        var allChanged: [(key: String, url: URL, mtime: TimeInterval)] = []

        for folder in folders {
            let syncDir = folder.url.appendingPathComponent(Self.macSyncPlaylistsDirectoryName, isDirectory: true)
            let changed = changedMacM3UFiles(in: syncDir, importedMtimes: importedMtimes)
            allChanged.append(contentsOf: changed)
        }

        guard !allChanged.isEmpty else { return }
        Logger.info("Found \(allChanged.count) new or changed M3U playlist file(s) in \(Self.macSyncPlaylistsDirectoryName)")

        let result = await playlistManager.importPlaylists(
            from: allChanged.map(\.url),
            replacingExisting: true
        )

        for (entry, single) in zip(allChanged, result.results) where !single.isCompleteFailure {
            importedMtimes[entry.key] = entry.mtime
        }
        userDefaults.set(importedMtimes, forKey: resolvedMtimesKey)
    }

    private func changedMacM3UFiles(
        in directory: URL,
        importedMtimes: [String: TimeInterval]
    ) -> [(key: String, url: URL, mtime: TimeInterval)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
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
            let key = file.standardizedFileURL.path
            let lastImported = importedMtimes[key]
            let isChanged = lastImported == nil
                || abs((lastImported ?? 0) - mtime) > TimeConstants.filesystemMtimeTolerance
            return isChanged ? (key, file, mtime) : nil
        }
    }
}
