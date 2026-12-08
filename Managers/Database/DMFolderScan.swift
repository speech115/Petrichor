//
// DatabaseManager class extension
//
// Coordinates folder scanning: reading metadata in batches, writing tracks,
// and reporting scan progress. Counting and enumeration live in DMFolderEnumeration.swift.
//

import Foundation
import GRDB

actor ScanState {
    var processedCount = 0
    var failedFiles: [(url: URL, error: Error)] = []
    var skippedFiles: [(url: URL, extension: String)] = []

    func incrementProcessed(by count: Int) { processedCount += count }
    func addFailedFiles(_ files: [(url: URL, error: Error)]) { failedFiles.append(contentsOf: files) }
    func addSkippedFiles(_ files: [(url: URL, extension: String)]) { skippedFiles.append(contentsOf: files) }
    func getProcessedCount() -> Int { processedCount }
    func getFailedFiles() -> [(url: URL, error: Error)] { failedFiles }
    func getSkippedFiles() -> [(url: URL, extension: String)] { skippedFiles }
}

struct GlobalScanProgress {
    let processed: Int
    let total: Int
    let added: Int
    let isInitial: Bool
}

actor GlobalScanState {
    let totalFiles: Int
    let isInitialScan: Bool
    var processedFiles = 0
    var tracksAdded = 0

    init(totalFiles: Int, isInitialScan: Bool = false) {
        self.totalFiles = totalFiles
        self.isInitialScan = isInitialScan
    }

    func incrementProcessed(by count: Int) { processedFiles += count }
    func incrementTracksAdded(by count: Int) { tracksAdded += count }

    func getProgress() -> GlobalScanProgress {
        GlobalScanProgress(processed: processedFiles, total: totalFiles, added: tracksAdded, isInitial: isInitialScan)
    }
}

extension DatabaseManager {
    func scanFoldersForTracks(
        _ folders: [Folder],
        showActivityInTray: Bool = true,
        isInitialScan: Bool = false
    ) async throws {
        let supportedExtensions = AudioFormat.supportedExtensions
        if showActivityInTray && !folders.isEmpty {
            await MainActor.run {
                let message = isInitialScan
                    ? String(localized: "Scanning your music library...")
                    : String(localized: "Scanning \(folders.count) folders...")
                NotificationManager.shared.startActivity(message)
            }
        }

        let totalFiles = await countTotalScanFiles(in: folders, supportedExtensions: supportedExtensions)
        let globalScanState = GlobalScanState(totalFiles: totalFiles, isInitialScan: isInitialScan)

        ArtistParser.loadKnownArtists()
        // Balanced unload on every exit path, including throws from post-scan steps.
        defer { ArtistParser.unloadKnownArtists() }

        for (index, folder) in folders.enumerated() {
            do {
                try await scanSingleFolder(folder, supportedExtensions: supportedExtensions, globalScanState: globalScanState)
            } catch {
                Logger.error("Failed to scan folder \(folder.name): \(error)")
                await NotificationManager.shared.addMessage(.error, String(localized: "Failed to scan folder '\(folder.name)'"))
            }
            if (index + 1).isMultiple(of: 2) {
                await Task.yield()
            }
        }

        try await finalizeAllFolderScans(showActivityInTray: showActivityInTray)
    }

    private func countTotalScanFiles(in folders: [Folder], supportedExtensions: [String]) async -> Int {
        let isSlowFS = folders.first.map { FilesystemUtils.isSlowFilesystem(url: $0.url) } ?? false
        guard !isSlowFS else { return 0 }
        var total = 0
        for folder in folders {
            total += await countFilesInFolder(folder, supportedExtensions: supportedExtensions)
        }
        return total
    }

    private func finalizeAllFolderScans(showActivityInTray: Bool) async throws {
        // Post-scan cleanup: stats count non-duplicate tracks, so run after duplicate marking.
        do {
            try await normalizeCompilationAlbums()
            await detectAndMarkDuplicates()
            try await dbQueue.write { db in try self.updateEntityStats(in: db) }
            try await cleanupOrphanedData()
        } catch {
            if showActivityInTray {
                await MainActor.run { NotificationManager.shared.stopActivity() }
            }
            throw error
        }

        await MainActor.run {
            self.scanActivity.scanStatusMessage = String(localized: "Scan complete")
            if showActivityInTray {
                NotificationManager.shared.stopActivity()
            }
            let completionMessage = String(localized: "Library scan complete: \(self.getTotalTrackCount()) tracks found")
            NotificationManager.shared.addMessage(.info, completionMessage)
        }
    }

    func updateFolderTrackCount(_ folder: Folder) async throws {
        try await dbQueue.write { db in
            let count = try Track.filter(Track.Columns.folderId == folder.id).fetchCount(db)
            var updatedFolder = folder
            updatedFolder.trackCount = count
            updatedFolder.dateUpdated = Date()
            try updatedFolder.update(db)
        }
    }

    func scanSingleFolder(
        _ folder: Folder,
        supportedExtensions: [String],
        hardRefresh: Bool = false,
        globalScanState: GlobalScanState? = nil
    ) async throws {
        guard let folderId = folder.id else {
            Logger.error("Folder has no ID")
            throw DatabaseError.invalidFolderId
        }

        let scanState = ScanState()
        let isSlowFS = FilesystemUtils.isSlowFilesystem(url: folder.url)
        let enumeration = try enumerateFolderContents(
            from: folder.url,
            supportedExtensions: supportedExtensions,
            deferArtworkLoading: isSlowFS
        )
        logAndRecordEnumeration(enumeration, for: folder, scanState: scanState)
        await scanState.addSkippedFiles(enumeration.unsupportedFiles)
        let (existingTracksByPath, albumIdsMissingArtwork) = try await loadFolderScanContext(
            folderId: folderId,
            folderName: folder.name
        )
        // Tracks absent from disk survive on purpose (ADR-0001).
        if enumeration.musicFiles.isEmpty {
            try await updateFolderTrackCount(folder)
            return
        }

        try await processMusicFilesInBatches(
            musicFiles: enumeration.musicFiles,
            folderId: folderId,
            artworkMap: enumeration.artworkMap,
            artworkPaths: enumeration.artworkPaths,
            folderName: folder.name,
            hardRefresh: hardRefresh,
            existingTracksByPath: existingTracksByPath,
            albumIdsMissingArtwork: albumIdsMissingArtwork,
            scanState: scanState,
            globalScanState: globalScanState
        )
        try await finalizeScan(folderId: folderId, folder: folder, scanState: scanState)
    }

    private func logAndRecordEnumeration(_ enumeration: FolderEnumerationResult, for folder: Folder, scanState: ScanState) {
        if !enumeration.failedPaths.isEmpty {
            let sample = enumeration.failedPaths.prefix(3).joined(separator: ", ")
            Logger.warning("Incomplete scan of \(folder.name); skipped unreadable paths: \(sample)")
        }
        let artworkCount = enumeration.artworkMap.count + enumeration.artworkPaths.count
        if artworkCount > 0 {
            Logger.info("Found artwork in \(artworkCount) directories within \(folder.name)")
        }
    }

    private func loadFolderScanContext(
        folderId: Int64,
        folderName: String
    ) async throws -> ([String: Track], Set<Int64>) {
        try await dbQueue.read { db in
            let tracks = try Track.filter(Track.Columns.folderId == folderId).fetchAll(db)
            var tracksByPath: [String: Track] = [:]
            for track in tracks.sorted(by: { ($0.trackId ?? .max) < ($1.trackId ?? .max) }) {
                let path = LibraryPathStore.storedPath(for: track.url)
                if let existing = tracksByPath[path] {
                    Logger.warning(
                        "Duplicate normalized track path in folder \(folderName): \(path) "
                            + "(keeping ID \(existing.trackId ?? -1), ignoring ID \(track.trackId ?? -1))"
                    )
                    continue
                }
                tracksByPath[path] = track
            }
            let missingArtworkAlbumIds = Set(
                try Int64.fetchAll(db, sql: "SELECT id FROM albums WHERE artwork_data IS NULL OR artwork_thumbnail IS NULL")
            )
            return (tracksByPath, missingArtworkAlbumIds)
        }
    }

    func scanProgressDetail(_ progress: GlobalScanProgress) -> String {
        let base = progress.total > 0
            ? String(localized: "\(progress.processed) of \(progress.total) files processed")
            : String(localized: "\(progress.processed) files processed")
        guard progress.added > 0 else { return base }
        let suffix = progress.isInitial
            ? String(localized: "\(progress.added) tracks found")
            : String(localized: "\(progress.added) new tracks found")
        return "\(base) • \(suffix)"
    }

    private func processMusicFilesInBatches(
        musicFiles: [URL],
        folderId: Int64,
        artworkMap: [URL: Data],
        artworkPaths: [URL: URL] = [:],
        folderName: String,
        hardRefresh: Bool = false,
        existingTracksByPath: [String: Track],
        albumIdsMissingArtwork: Set<Int64> = [],
        scanState: ScanState,
        globalScanState: GlobalScanState? = nil
    ) async throws {
        let totalFiles = musicFiles.count
        for batch in musicFiles.chunked(into: 500) {
            let batchWithFolderId = batch.map { (url: $0, folderId: folderId) }
            do {
                try await processBatch(
                    batchWithFolderId,
                    artworkMap: artworkMap,
                    artworkPaths: artworkPaths,
                    hardRefresh: hardRefresh,
                    existingTracksByPath: existingTracksByPath,
                    albumIdsMissingArtwork: albumIdsMissingArtwork,
                    scanState: scanState,
                    folderName: folderName,
                    totalFilesInFolder: totalFiles,
                    globalScanState: globalScanState
                )
            } catch {
                await scanState.addFailedFiles(batch.map { (url: $0, error: error) })
                Logger.error("Failed to process batch in folder \(folderName): \(error)")
            }
        }
    }

    /// Finalize the scan - update metadata, detect duplicates, and report results.
    private func finalizeScan(folderId: Int64, folder: Folder, scanState: ScanState) async throws {
        try await updateFolderMetadata(folderId)

        let processedCount = await scanState.getProcessedCount()
        let failedFiles = await scanState.getFailedFiles()
        let skippedFiles = await scanState.getSkippedFiles()

        if !failedFiles.isEmpty {
            await MainActor.run {
                let message = failedFiles.count == 1
                    ? String(localized: "Failed to process 1 file in '\(folder.name)'")
                    : String(localized: "Failed to process \(failedFiles.count) files in '\(folder.name)'")
                NotificationManager.shared.addMessage(.warning, message)
            }
        }

        if !skippedFiles.isEmpty {
            await reportSkippedFiles(skippedFiles, in: folder)
        }

        Logger.info(
            "Completed scanning folder \(folder.name): \(processedCount) processed, "
                + "\(failedFiles.count) failed, \(skippedFiles.count) skipped"
        )
    }

    private func reportSkippedFiles(_ skippedFiles: [(url: URL, extension: String)], in folder: Folder) async {
        let extensionCounts = Dictionary(grouping: skippedFiles) { $0.extension }
            .mapValues(\.count)
            .sorted { $0.value > $1.value }
        let topExtensions = extensionCounts.prefix(3)
            .map { ".\($0.key.uppercased()) (\($0.value))" }
            .joined(separator: ", ")

        await MainActor.run {
            let message = skippedFiles.count == 1
                ? String(localized: "1 file skipped in '\(folder.name)' - unsupported format")
                : String(localized: "\(skippedFiles.count) files skipped in '\(folder.name)' - unsupported formats: \(topExtensions)")
            NotificationManager.shared.addMessage(.warning, message)
        }
    }
}
