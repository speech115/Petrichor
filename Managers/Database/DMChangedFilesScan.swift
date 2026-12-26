//
// DatabaseManager class extension
//
// Adds a handful of new or modified files without rescanning their folder.
//

import Foundation

extension DatabaseManager {
    /// Reads just the given new or modified files of an already scanned
    /// folder, instead of walking and re-checking every file in it.
    func scanChangedFiles(_ files: [URL], in folder: Folder) async throws {
        guard let folderId = folder.id else { throw DatabaseError.invalidFolderId }
        let readable = files.filter { FileManager.default.isReadableFile(atPath: $0.path) }
        guard !readable.isEmpty else { return }

        ArtistParser.loadKnownArtists()
        defer { ArtistParser.unloadKnownArtists() }

        let context = try await loadFolderScanContext(folderId: folderId, folderName: folder.name)
        try await processBatch(
            readable.map { (url: $0, folderId: folderId) },
            artworkPaths: folderArtworkPaths(in: Set(readable.map { $0.deletingLastPathComponent() })),
            existingTracksByPath: context.0,
            albumIdsMissingArtwork: context.1
        )
        try await consolidateScannedTracks()
        await MainActor.run {
            NotificationCenter.default.post(name: .libraryDataDidChange, object: nil)
        }
        Logger.info("Scanned \(readable.count) changed file(s) in \(folder.name)")
    }
}
