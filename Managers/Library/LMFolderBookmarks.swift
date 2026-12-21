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
    nonisolated internal static func resolveBookmark(for folder: Folder) throws -> (url: URL, isStale: Bool) {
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

    nonisolated internal func resolveBookmark(for folder: Folder) throws -> (url: URL, isStale: Bool) {
        try Self.resolveBookmark(for: folder)
    }

    nonisolated internal func retainSecurityScopedAccess(
        to url: URL,
        for folder: Folder,
        restartExisting: Bool = false
    ) -> Bool {
        securityScopedFolderStore.retain(url: url, for: folder, restartExisting: restartExisting)
    }

    internal func prepareFolderForScanning(_ folder: Folder) async throws -> Folder {
        await awaitFolderAccessResolution()
        var effectiveFolder = folder
        if folder.bookmarkData != nil, let updated = folders.first(where: { $0.id == folder.id }) {
            effectiveFolder = updated
        }
        if let bookmarkData = effectiveFolder.bookmarkData {
            effectiveFolder = try await prepareBookmarkFolder(effectiveFolder, bookmarkData: bookmarkData)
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
        try Task.checkCancellation()
        let relocated = try databaseManager.relocateFolder(folder, to: url, bookmarkData: bookmark)
        await MainActor.run {
            if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[index] = relocated
            }
            libraryRevision += 1
            AppCoordinator.shared?.playlistManager.reconcileRelocatedTracks(reloadingInterruptedLoads: true)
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

    nonisolated internal static func validateFolderForScanning(_ url: URL, name: String) throws {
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

    nonisolated internal func validateFolderForScanning(_ url: URL, name: String) throws {
        try Self.validateFolderForScanning(url, name: name)
    }

    /// Stops the security-scoped access of every folder whose id `release` picks.
    nonisolated internal func releaseSecurityScopedAccess(where release: (Int64) -> Bool) {
        securityScopedFolderStore.release(where: release)
    }

    // MARK: - Startup Bookmark Resolution

    nonisolated internal static func resolveLibraryFolder(
        _ folder: Folder,
        context: FolderResolutionContext
    ) -> FolderResolutionOutcome {
        if let bookmarkData = folder.bookmarkData {
            if let outcome = resolveFolderWithBookmark(folder, bookmarkData: bookmarkData, context: context),
               outcome.accessible {
                return outcome
            }
        } else {
            // Expected on iOS, where the library folder needs no bookmark (`LibraryPathStore`).
            Logger.info("No bookmark data for \(folder.name)")
        }

        if FileManager.default.fileExists(atPath: folder.url.path) {
            return attemptFallbackBookmark(for: folder, context: context)
        }
        return FolderResolutionOutcome(folder: folder, accessible: false)
    }

    nonisolated private static func resolveFolderWithBookmark(
        _ folder: Folder, bookmarkData: Data, context: FolderResolutionContext
    ) -> FolderResolutionOutcome? {
        do {
            let resolvedBookmark = try resolveBookmark(for: folder)
            let resolvedURL = resolvedBookmark.url
            guard !Task.isCancelled,
                  context.securityScopedFolderStore.retain(
                      url: resolvedURL,
                      for: folder,
                      expectedGeneration: context.expectedGeneration
                  ) else {
                Logger.error("Failed to start accessing security scoped resource for \(folder.name)")
                return nil
            }
            return handleAccessibleBookmark(
                folder,
                bookmarkData: bookmarkData,
                resolvedURL: resolvedURL,
                isStale: resolvedBookmark.isStale,
                context: context
            )
        } catch {
            Logger.error("Failed to resolve bookmark for \(folder.name): \(error)")
            return nil
        }
    }

    nonisolated private static func handleAccessibleBookmark(
        _ folder: Folder,
        bookmarkData: Data,
        resolvedURL: URL,
        isStale: Bool,
        context: FolderResolutionContext
    ) -> FolderResolutionOutcome {
        let storedPath = folder.url.standardizedFileURL.path
        let resolvedPath = resolvedURL.standardizedFileURL.path
        if storedPath != resolvedPath {
            return relocateLoadedFolder(folder, bookmarkData: bookmarkData, resolvedURL: resolvedURL, context: context)
        }

        var effectiveFolder = folder
        var pendingUpdate: BookmarkUpdate?
        if isStale, let folderId = folder.id,
           let refreshed = refreshStaleBookmark(for: folder, resolvedURL: resolvedURL, folderId: folderId) {
            effectiveFolder.bookmarkData = refreshed.data
            pendingUpdate = refreshed
        }
        Logger.info("Successfully resolved bookmark for \(effectiveFolder.name)")
        return FolderResolutionOutcome(folder: effectiveFolder, bookmarkUpdate: pendingUpdate, accessible: true)
    }

    nonisolated private static func relocateLoadedFolder(
        _ folder: Folder, bookmarkData: Data, resolvedURL: URL, context: FolderResolutionContext
    ) -> FolderResolutionOutcome {
        let storedPath = folder.url.standardizedFileURL.path
        let resolvedPath = resolvedURL.standardizedFileURL.path
        guard !Task.isCancelled,
              context.securityScopedFolderStore.currentLoadGeneration() == context.expectedGeneration else {
            return FolderResolutionOutcome(folder: folder, accessible: false)
        }
        do {
            try validateFolderForScanning(resolvedURL, name: folder.name)
            let refreshedBookmark = (try? resolvedURL.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )) ?? bookmarkData
            guard !Task.isCancelled,
                  context.securityScopedFolderStore.currentLoadGeneration() == context.expectedGeneration else {
                return FolderResolutionOutcome(folder: folder, accessible: false)
            }
            let relocated = try context.databaseManager.relocateFolder(folder, to: resolvedURL, bookmarkData: refreshedBookmark)
            Logger.info("Relocated watched folder from \(storedPath) to \(resolvedPath)")
            Logger.info("Successfully resolved bookmark for \(relocated.name)")
            return FolderResolutionOutcome(folder: relocated, relocatedName: relocated.name, accessible: true)
        } catch {
            context.securityScopedFolderStore.release { $0 == folder.id }
            Logger.error("Failed to relocate watched folder from \(storedPath) to \(resolvedPath): \(error)")
            return FolderResolutionOutcome(folder: folder, failedRelocationName: folder.name, accessible: true)
        }
    }

    nonisolated private static func refreshStaleBookmark(for folder: Folder, resolvedURL: URL, folderId: Int64) -> BookmarkUpdate? {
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

    nonisolated private static func attemptFallbackBookmark(
        for folder: Folder,
        context: FolderResolutionContext
    ) -> FolderResolutionOutcome {
        Logger.info("Attempting to create new bookmark for accessible folder \(folder.name)")
        requestICloudDownloadIfNeeded(for: folder)
        guard !Task.isCancelled,
              context.securityScopedFolderStore.retain(
                  url: folder.url,
                  for: folder,
                  expectedGeneration: context.expectedGeneration
              ) else {
            return FolderResolutionOutcome(folder: folder, accessible: false)
        }
        do {
            let newBookmarkData = try folder.url.bookmarkData(
                options: LibraryPathStore.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            var updatedFolder = folder
            updatedFolder.bookmarkData = newBookmarkData
            let update = updatedFolder.id.map {
                BookmarkUpdate(folderId: $0, path: updatedFolder.url.path, data: newBookmarkData)
            }
            Logger.info("Created new bookmark for \(folder.name)")
            return FolderResolutionOutcome(folder: updatedFolder, bookmarkUpdate: update, accessible: true)
        } catch {
            Logger.error("Failed to create new bookmark for \(folder.name): \(error)")
            return FolderResolutionOutcome(folder: folder, accessible: false)
        }
    }

    /// iCloud Drive folders may be cloud-only; ask the system to materialize them.
    nonisolated private static func requestICloudDownloadIfNeeded(for folder: Folder) {
        guard FileManager.default.isUbiquitousItem(at: folder.url) else { return }
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: folder.url)
            Logger.info("Requested iCloud download for \(folder.name)")
        } catch { Logger.error("Failed to request iCloud download for \(folder.name): \(error)") }
    }
}
