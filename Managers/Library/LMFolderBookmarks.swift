import Foundation

private enum FolderAccessError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let name):
            return "Folder '\(name)' is unavailable or cannot be read"
        }
    }
}

extension LibraryManager {
    internal func resolveBookmark(for folder: Folder) throws -> (url: URL, isStale: Bool) {
        guard let bookmarkData = folder.bookmarkData else { throw CocoaError(.fileReadNoPermission) }
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: LibraryPathStore.bookmarkResolutionOptions,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url.standardizedFileURL, isStale)
    }

    internal func retainSecurityScopedAccess(
        to url: URL,
        for folder: Folder,
        restartExisting: Bool = false
    ) -> Bool {
        guard let folderId = folder.id else { return false }
        let standardizedURL = url.standardizedFileURL
        securityScopedFolderURLsLock.lock()
        defer { securityScopedFolderURLsLock.unlock() }
        if !restartExisting, securityScopedFolderURLs[folderId]?.path == standardizedURL.path { return true }
        guard standardizedURL.startAccessingSecurityScopedResource() else { return false }
        let previousURL = securityScopedFolderURLs.updateValue(standardizedURL, forKey: folderId)
        previousURL?.stopAccessingSecurityScopedResource()
        return true
    }

    internal func prepareFolderForScanning(_ folder: Folder) async throws -> Folder {
        var effectiveFolder = folder
        if let bookmarkData = folder.bookmarkData {
            effectiveFolder = try await prepareBookmarkFolder(folder, bookmarkData: bookmarkData)
        }
        try validateFolderForScanning(effectiveFolder.url, name: effectiveFolder.name)
        return effectiveFolder
    }

    private func prepareBookmarkFolder(_ folder: Folder, bookmarkData: Data) async throws -> Folder {
        let resolvedBookmark = try resolveBookmark(for: folder)
        let resolvedURL = resolvedBookmark.url
        guard retainSecurityScopedAccess(to: resolvedURL, for: folder, restartExisting: true) else {
            throw FolderAccessError.unavailable(folder.name)
        }
        try validateFolderForScanning(resolvedURL, name: folder.name)

        let needsRefresh = resolvedBookmark.isStale || resolvedURL.path != folder.url.standardizedFileURL.path
        let refreshedBookmark: Data
        if needsRefresh {
            refreshedBookmark = try resolvedURL.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } else {
            refreshedBookmark = bookmarkData
        }

        if resolvedURL.path != folder.url.standardizedFileURL.path {
            return try await applyRelocatedFolder(folder, to: resolvedURL, bookmark: refreshedBookmark)
        }
        if resolvedBookmark.isStale, let folderId = folder.id {
            return try await applyRefreshedBookmark(folder, folderId: folderId, bookmark: refreshedBookmark)
        }
        return folder
    }

    private func applyRelocatedFolder(_ folder: Folder, to url: URL, bookmark: Data) async throws -> Folder {
        let relocated = try databaseManager.relocateFolder(folder, to: url, bookmarkData: bookmark)
        await MainActor.run {
            if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[index] = relocated
            }
            AppCoordinator.shared?.playlistManager.reconcileRelocatedTracks()
            NotificationManager.shared.addMessage(
                .info,
                String(localized: "Updated the location of '\(relocated.name)'")
            )
        }
        return relocated
    }

    private func applyRefreshedBookmark(_ folder: Folder, folderId: Int64, bookmark: Data) async throws -> Folder {
        try await databaseManager.updateFolderBookmark(
            folderId,
            expectedPath: folder.url.path,
            bookmarkData: bookmark
        )
        var updated = folder
        updated.bookmarkData = bookmark
        let refreshedFolder = updated
        await MainActor.run {
            if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[index] = refreshedFolder
            }
        }
        return refreshedFolder
    }

    internal func validateFolderForScanning(_ url: URL, name: String) throws {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
        } catch {
            throw FolderAccessError.unavailable(name)
        }
        guard values.isDirectory == true, values.isReadable == true else {
            throw FolderAccessError.unavailable(name)
        }
    }

    /// Stops the security-scoped access of every folder whose id `release` picks.
    internal func releaseSecurityScopedAccess(where release: (Int64) -> Bool) {
        securityScopedFolderURLsLock.lock()
        let released = securityScopedFolderURLs.filter { release($0.key) }
        securityScopedFolderURLs = securityScopedFolderURLs.filter { !release($0.key) }
        securityScopedFolderURLsLock.unlock()
        released.values.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}
