import Foundation
import GRDB

private enum FolderRelocationError: LocalizedError {
    case missingFolderID
    case destinationAlreadyWatched(String)
    case trackOutsideFolder(String)
    case trackPathConflict(String)

    var errorDescription: String? {
        switch self {
        case .missingFolderID:
            return "Cannot relocate a folder without a database ID"
        case .destinationAlreadyWatched(let path):
            return "A watched folder already exists at \(path)"
        case .trackOutsideFolder(let path):
            return "Track path is outside its watched folder: \(path)"
        case .trackPathConflict(let path):
            return "A track already exists at the relocated path: \(path)"
        }
    }
}

extension DatabaseManager {
    /// Rebase a watched folder after its bookmark follows a filesystem rename.
    /// Existing IDs and scan metadata are preserved, so relocation does not re-ingest tracks.
    func relocateFolder(_ folder: Folder, to resolvedURL: URL, bookmarkData: Data) throws -> Folder {
        guard let folderId = folder.id else {
            throw FolderRelocationError.missingFolderID
        }

        let oldPath = LibraryPathStore.storedPath(for: folder.url)
        let newURL = resolvedURL.standardizedFileURL
        let newPath = LibraryPathStore.storedPath(for: newURL)
        guard oldPath != newPath else { return folder }

        return try dbQueue.write { db in
            try ensureDestinationUnwatched(newPath: newPath, excludingFolderId: folderId, in: db)
            let relocatedTracks = try collectRelocatedTracks(
                folderId: folderId,
                oldPath: oldPath,
                newPath: newPath,
                in: db
            )
            try checkTrackPathConflicts(relocatedTracks.map(\.path), excludingFolderId: folderId, in: db)
            try applyRelocatedTrackPaths(folderId: folderId, oldPath: oldPath, newPath: newPath, in: db)
            return try updateRelocatedFolderRecord(folder, newURL: newURL, folderId: folderId, bookmarkData: bookmarkData, in: db)
        }
    }

    private func ensureDestinationUnwatched(newPath: String, excludingFolderId folderId: Int64, in db: Database) throws {
        let destinationIsWatched = try Folder
            .filter(Folder.Columns.path == newPath)
            .filter(Folder.Columns.id != folderId)
            .fetchCount(db) > 0
        guard !destinationIsWatched else {
            throw FolderRelocationError.destinationAlreadyWatched(newPath)
        }
    }

    private func collectRelocatedTracks(
        folderId: Int64,
        oldPath: String,
        newPath: String,
        in db: Database
    ) throws -> [(id: Int64, path: String)] {
        let tracks = try Track
            .select(Track.Columns.trackId, Track.Columns.path)
            .filter(Track.Columns.folderId == folderId)
            .asRequest(of: Row.self)
            .fetchAll(db)
        return try tracks.map { track in
            let trackId: Int64 = track["id"]
            let trackPath: String = track["path"]
            guard let relocatedPath = rebasedPath(trackPath, from: oldPath, to: newPath) else {
                throw FolderRelocationError.trackOutsideFolder(trackPath)
            }
            return (trackId, relocatedPath)
        }
    }

    private func checkTrackPathConflicts(_ paths: [String], excludingFolderId folderId: Int64, in db: Database) throws {
        for chunk in paths.chunked(into: 500) {
            let conflictingPath = try Track
                .select(Track.Columns.path)
                .filter(chunk.contains(Track.Columns.path))
                .filter(Track.Columns.folderId != folderId)
                .asRequest(of: String.self)
                .fetchOne(db)
            if let conflictingPath {
                throw FolderRelocationError.trackPathConflict(conflictingPath)
            }
        }
    }

    private func applyRelocatedTrackPaths(folderId: Int64, oldPath: String, newPath: String, in db: Database) throws {
        let relocatedPathExpression = SQL(
            "\(newPath) || substr(\(Track.Columns.path), length(\(oldPath)) + 1)"
        ).sqlExpression
        try Track
            .filter(Track.Columns.folderId == folderId)
            .updateAll(db, Track.Columns.path.set(to: relocatedPathExpression))
    }

    private func updateRelocatedFolderRecord(
        _ folder: Folder,
        newURL: URL,
        folderId: Int64,
        bookmarkData: Data,
        in db: Database
    ) throws -> Folder {
        var relocatedFolder = Folder(url: newURL, id: folderId, bookmarkData: bookmarkData)
        relocatedFolder.trackCount = folder.trackCount
        relocatedFolder.dateAdded = folder.dateAdded
        relocatedFolder.dateUpdated = folder.dateUpdated
        relocatedFolder.shasumHash = folder.shasumHash
        try relocatedFolder.update(db)
        return relocatedFolder
    }

    private func rebasedPath(_ path: String, from oldRoot: String, to newRoot: String) -> String? {
        if path == oldRoot {
            return newRoot
        }

        let descendantPrefix = oldRoot.hasSuffix("/") ? oldRoot : "\(oldRoot)/"
        guard path.hasPrefix(descendantPrefix) else { return nil }

        return URL(fileURLWithPath: newRoot, isDirectory: true)
            .appendingPathComponent(String(path.dropFirst(descendantPrefix.count)))
            .standardizedFileURL
            .path
    }

    func updateFolderBookmark(_ folderId: Int64, expectedPath: String, bookmarkData: Data) async throws {
        _ = try await dbQueue.write { db in
            try Folder
                .filter(Folder.Columns.id == folderId)
                .filter(Folder.Columns.path == expectedPath)
                .updateAll(db, Folder.Columns.bookmarkData.set(to: bookmarkData))
        }
    }

    func updateFolderMetadata(_ folderId: Int64) async throws {
        let folderData = try await dbQueue.read { db in
            try Folder.fetchOne(db, key: folderId)
        }
        guard let folder = folderData else { return }

        let hash = await FilesystemUtils.computeFolderHash(for: folder.url)
        try await dbQueue.write { db in
            guard var folder = try Folder.fetchOne(db, key: folderId) else { return }

            if let attributes = try? FileManager.default.attributesOfItem(atPath: folder.url.path),
               let fsModDate = attributes[.modificationDate] as? Date {
                folder.dateUpdated = fsModDate
            } else {
                folder.dateUpdated = Date()
            }

            if let hash {
                folder.shasumHash = hash
                Logger.info("Updated hash for folder \(folder.name)")
            } else {
                Logger.warning("Failed to calculate hash for folder \(folder.name)")
            }

            folder.trackCount = try Track
                .filter(Track.Columns.folderId == folderId)
                .filter(Track.Columns.isDuplicate == false)
                .fetchCount(db)

            try folder.update(db)
        }
    }
}
