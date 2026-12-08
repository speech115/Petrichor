//
// DatabaseManager class extension
//
// This extension contains all the folder management methods which allow mapping folders in the app
// and create corresponding records in `folders` table in the db. Scanning folders for tracks lives
// in `DMFolderScan`.
//

import Darwin
import Foundation
import GRDB

extension DatabaseManager {
    func addFolders(
        _ urls: [URL],
        bookmarkDataMap: [URL: Data],
        completion: @escaping @MainActor @Sendable (Result<[Folder], Error>) -> Void
    ) {
        Task(priority: .utility) {
            do {
                let folders = try await addFoldersAsync(urls, bookmarkDataMap: bookmarkDataMap)
                await MainActor.run {
                    completion(.success(folders))
                }
            } catch {
                await MainActor.run {
                    completion(.failure(error))
                    Logger.error("Failed to add folders: \(error)")
                    NotificationManager.shared.addMessage(.error, String(localized: "Failed to add folders"))
                }
            }
        }
    }

    func addFoldersAsync(_ urls: [URL], bookmarkDataMap: [URL: Data]) async throws -> [Folder] {
        await MainActor.run {
            self.scanActivity.isScanning = true
            self.scanActivity.scanStatusMessage = String(localized: "Adding folders...")
        }

        var isInitialScan = false
        do {
            let addedFolders = try await upsertFolders(urls, bookmarkDataMap: bookmarkDataMap)
            let existingTrackCount = try await dbQueue.read { try Track.fetchCount($0) }
            isInitialScan = existingTrackCount == 0

            await postFolderAddNotifications(addedFolders: addedFolders, isInitialScan: isInitialScan)
            if !addedFolders.isEmpty {
                try await scanFoldersForTracks(addedFolders, showActivityInTray: true, isInitialScan: isInitialScan)
            }
            await finishFolderAddScan(isInitialScan: isInitialScan)
            return addedFolders
        } catch {
            await handleFolderAddScanFailure(isInitialScan: isInitialScan)
            throw error
        }
    }

    private func upsertFolders(_ urls: [URL], bookmarkDataMap: [URL: Data]) async throws -> [Folder] {
        try await dbQueue.write { db in
            var folders: [Folder] = []
            for url in urls {
                if let saved = try self.upsertSingleFolder(url, bookmarkData: bookmarkDataMap[url], in: db) {
                    folders.append(saved)
                }
            }
            return folders
        }
    }

    private func upsertSingleFolder(_ url: URL, bookmarkData: Data?, in db: Database) throws -> Folder? {
        let storedPath = LibraryPathStore.storedPath(for: url)
        if var existing = try Folder.filter(Folder.Columns.path == storedPath).fetchOne(db) {
            existing.bookmarkData = bookmarkData
            try existing.update(db)
            Logger.info("Folder already exists: \(existing.name) with ID: \(existing.id ?? -1), updated bookmark")
            return existing
        }

        var folder = Folder(url: url, bookmarkData: bookmarkData)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fsModDate = attributes[.modificationDate] as? Date {
            folder.dateUpdated = fsModDate
        }
        try folder.insert(db)
        if let inserted = try Folder.filter(Folder.Columns.path == storedPath).fetchOne(db) {
            Logger.info("Added new folder: \(inserted.name) with ID: \(inserted.id ?? -1)")
            return inserted
        }
        return nil
    }

    private func postFolderAddNotifications(addedFolders: [Folder], isInitialScan: Bool) async {
        // Post .initialScanStarted before folders publish so the shell cannot flash empty UI.
        await MainActor.run {
            if isInitialScan {
                NotificationCenter.default.post(name: .initialScanStarted, object: nil)
            }
            NotificationCenter.default.post(name: .foldersAddedToDatabase, object: addedFolders)
        }
    }

    private func finishFolderAddScan(isInitialScan: Bool) async {
        await MainActor.run {
            self.scanActivity.finishScan()
            if isInitialScan {
                NotificationCenter.default.post(name: .initialScanCompleted, object: nil)
            }
        }
        try? await dbQueue.writeWithoutTransaction { _ in }
        if !isInitialScan {
            await MainActor.run {
                NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
            }
        }
    }

    private func handleFolderAddScanFailure(isInitialScan: Bool) async {
        await MainActor.run {
            self.scanActivity.finishScan()
            if isInitialScan {
                NotificationCenter.default.post(name: .initialScanCompleted, object: nil)
            }
        }
    }

    func getAllFolders() -> [Folder] {
        do {
            return try dbQueue.read { db in
                try Folder
                    .order(Folder.Columns.name)
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to fetch folders: \(error)")
            return []
        }
    }

    func refreshFolder(
        _ folder: Folder,
        hardRefresh: Bool = false,
        manageActivityIndicator: Bool = true,
        globalScanState: GlobalScanState? = nil,
        _ completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void
    ) {
        Task {
            do {
                try await performFolderRefresh(
                    folder,
                    hardRefresh: hardRefresh,
                    manageActivityIndicator: manageActivityIndicator,
                    globalScanState: globalScanState
                )
                await MainActor.run { completion(.success(())) }
            } catch {
                await MainActor.run {
                    self.finishFolderRefreshUI(manageActivityIndicator: manageActivityIndicator)
                    completion(.failure(error))
                    Logger.error("Failed to refresh folder \(folder.name): \(error)")
                    NotificationManager.shared.addMessage(.error, String(localized: "Failed to refresh folder \(folder.name)"))
                }
            }
        }
    }

    private func performFolderRefresh(
        _ folder: Folder,
        hardRefresh: Bool,
        manageActivityIndicator: Bool,
        globalScanState: GlobalScanState?
    ) async throws {
        await MainActor.run {
            self.scanActivity.isScanning = true
            self.scanActivity.scanStatusMessage = String(localized: "Refreshing \(folder.name)...")
            if manageActivityIndicator {
                NotificationManager.shared.startActivity(String(localized: "Refreshing \(folder.name)..."))
            }
        }

        let trackCountBefore = getTrackCountForFolder(folder.id ?? -1)
        Logger.info("Starting refresh for folder \(folder.name) with \(trackCountBefore) tracks")

        ArtistParser.loadKnownArtists()
        defer { ArtistParser.unloadKnownArtists() }

        try await scanSingleFolder(
            folder,
            supportedExtensions: AudioFormat.supportedExtensions,
            hardRefresh: hardRefresh,
            globalScanState: globalScanState
        )
        if let folderId = folder.id {
            try await updateFolderMetadata(folderId)
        }

        let trackCountAfter = getTrackCountForFolder(folder.id ?? -1)
        Logger.info("Completed refresh for folder \(folder.name) with \(trackCountAfter) tracks (was \(trackCountBefore))")

        try await normalizeCompilationAlbums()
        await detectAndMarkDuplicates()
        try await dbQueue.write { db in try self.updateEntityStats(in: db) }
        try await cleanupOrphanedData()

        await MainActor.run {
            self.finishFolderRefreshUI(manageActivityIndicator: manageActivityIndicator)
        }
    }

    @MainActor
    private func finishFolderRefreshUI(manageActivityIndicator: Bool) {
        scanActivity.finishScan()
        if manageActivityIndicator {
            NotificationManager.shared.stopActivity()
        }
    }

    func removeFolder(_ folder: Folder, completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        Task {
            do {
                _ = try await dbQueue.write { db in
                    try folder.delete(db)
                }
                try await cleanupOrphanedData()
                Logger.info("Removed folder '\(folder.name)' and cleaned up orphaned data")
                await MainActor.run { completion(.success(())) }
            } catch {
                await MainActor.run {
                    completion(.failure(error))
                    Logger.error("Failed to remove folder '\(folder.name)': \(error)")
                    NotificationManager.shared.addMessage(.error, String(localized: "Failed to remove folder '\(folder.name)'"))
                }
            }
        }
    }
}
