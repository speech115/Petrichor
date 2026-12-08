//
// PlaylistManager class extension
//
// This extension contains methods for importing and exporting M3U playlists.
//

import Foundation

// MARK: - PlaylistManager Extension

extension PlaylistManager {
    // MARK: - Import

    /// Manual import (the "Import Playlists" button): a file whose name
    /// already matches a playlist creates "Name 2" instead of touching it.
    ///
    /// Auto-import (iOS reconciliation, `replacingExisting`): an M3U whose
    /// name matches an existing regular playlist replaces that playlist's
    /// order and composition instead of creating a duplicate. Smart playlists
    /// are never matched — they rebuild from their rules (ADR-0002).
    func importPlaylists(from urls: [URL], replacingExisting: Bool = false) async -> BulkImportResult {
        let existingNames = await fetchExistingPlaylistNames()
        var usedNames = Set(existingNames.map { $0.lowercased() })
        var results: [PlaylistImportResult] = []
        
        for url in urls {
            let didStartAccess = url.startAccessingSecurityScopedResource()
            let result = await importSinglePlaylist(from: url, usedNames: usedNames, replacingExisting: replacingExisting)
            results.append(result)
            
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
            
            usedNames.insert(result.playlistName.lowercased())
        }
        
        return BulkImportResult(results: results)
    }
    
    private func fetchExistingPlaylistNames() async -> [String] {
        await MainActor.run { playlists.map { $0.name } }
    }
    
    private func importSinglePlaylist(
        from url: URL,
        usedNames: Set<String>,
        replacingExisting: Bool
    ) async -> PlaylistImportResult {
        let basePlaylistName = url.deletingPathExtension().lastPathComponent
        let sourceDirectory = url.deletingLastPathComponent()
        
        guard let data = try? Data(contentsOf: url),
              let content = Self.decodeM3UData(data) else {
            Logger.error("Failed to read '\(url.lastPathComponent)' (tried UTF-8 and Latin-1)")
            return PlaylistImportResult(
                playlistName: basePlaylistName,
                totalTracksInFile: 0,
                tracksAdded: 0,
                tracksMissing: [],
                error: M3UImportError.fileReadFailed(filename: url.lastPathComponent)
            )
        }
        
        return await processM3UContent(
            content,
            playlistName: basePlaylistName,
            usedNames: usedNames,
            sourceDirectory: sourceDirectory,
            replacingExisting: replacingExisting
        )
    }
    
    private func processM3UContent(
        _ content: String,
        playlistName: String,
        usedNames: Set<String>,
        sourceDirectory: URL? = nil,
        replacingExisting: Bool = false
    ) async -> PlaylistImportResult {
        let trackPaths = parseM3UContent(content)
        guard !trackPaths.isEmpty else {
            Logger.error("Empty M3U file: \(playlistName)")
            return PlaylistImportResult(
                playlistName: playlistName,
                totalTracksInFile: 0,
                tracksAdded: 0,
                tracksMissing: [],
                error: M3UImportError.emptyFile(filename: "\(playlistName).m3u")
            )
        }
        guard let dbManager = libraryManager?.databaseManager else {
            Logger.error("Import failed - '\(playlistName)': no database manager")
            return PlaylistImportResult(
                playlistName: playlistName,
                totalTracksInFile: trackPaths.count,
                tracksAdded: 0,
                tracksMissing: trackPaths,
                error: nil
            )
        }
        return await resolveAndSaveImportedPlaylist(
            trackPaths: trackPaths,
            playlistName: playlistName,
            usedNames: usedNames,
            sourceDirectory: sourceDirectory,
            replacingExisting: replacingExisting,
            using: dbManager
        )
    }

    private func resolveAndSaveImportedPlaylist(
        trackPaths: [String],
        playlistName: String,
        usedNames: Set<String>,
        sourceDirectory: URL?,
        replacingExisting: Bool,
        using dbManager: DatabaseManager
    ) async -> PlaylistImportResult {
        let resolved = await M3UTrackResolver.resolveTracks(for: trackPaths, sourceDirectory: sourceDirectory, using: dbManager.m3uQuery())
        let matched = resolved.compactMap { $0 }
        let unmatched = zip(trackPaths, resolved).compactMap { $1 == nil ? $0 : nil }
        guard !matched.isEmpty else {
            Logger.error("Import failed - '\(playlistName)': 0/\(trackPaths.count) tracks found in library")
            return PlaylistImportResult(
                playlistName: playlistName,
                totalTracksInFile: trackPaths.count,
                tracksAdded: 0,
                tracksMissing: unmatched,
                error: nil
            )
        }
        logPartialImport(playlistName: playlistName, matchedCount: matched.count, totalCount: trackPaths.count, unmatchedPaths: unmatched)
        let finalName = await persistImportedPlaylist(
            baseName: playlistName,
            usedNames: usedNames,
            tracks: matched,
            replacingExisting: replacingExisting
        )
        return PlaylistImportResult(
            playlistName: finalName,
            totalTracksInFile: trackPaths.count,
            tracksAdded: matched.count,
            tracksMissing: unmatched,
            error: nil
        )
    }

    private func logPartialImport(
        playlistName: String,
        matchedCount: Int,
        totalCount: Int,
        unmatchedPaths: [String]
    ) {
        guard !unmatchedPaths.isEmpty else { return }
        let sample = unmatchedPaths.prefix(3).joined(separator: ", ")
        let more = unmatchedPaths.count > 3 ? " (+\(unmatchedPaths.count - 3) more)" : ""
        Logger.warning(
            "Partial import - '\(playlistName)': \(matchedCount)/\(totalCount) tracks. Missing: \(sample)\(more)"
        )
    }

    private func persistImportedPlaylist(
        baseName: String,
        usedNames: Set<String>,
        tracks: [Track],
        replacingExisting: Bool
    ) async -> String {
        let existingPlaylist = replacingExisting
            ? await findExistingRegularPlaylist(named: baseName)
            : nil
        let finalName = existingPlaylist?.name
            ?? generateUniquePlaylistName(baseName: baseName, existingNames: usedNames)

        await MainActor.run {
            if let existing = existingPlaylist {
                replaceImportedPlaylist(existing, with: tracks)
            } else {
                _ = createPlaylist(name: finalName, tracks: tracks)
            }
        }
        return finalName
    }
    
    /// The text of an M3U file. A UTF-16 byte order mark is unambiguous and
    /// wins; otherwise UTF-8, else Latin-1 (which accepts any byte). Windows
    /// tools write UTF-16 playlists, which UTF-8 rejects and Latin-1 turns
    /// into NUL-riddled noise that matches nothing.
    nonisolated static func decodeM3UData(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// M3U seam (design spec, "Разбор M3U"): turns file content into the
    /// ordered track entries, keeping numeric prefixes and relative paths
    /// exactly as written. Non-empty, non-comment lines in file order.
    ///
    /// Lines end at CR, LF or CRLF only: U+0085 and U+2028 are ordinary
    /// characters of a path here (`.newlines` would cut an entry in two).
    /// A leading byte order mark is not part of the header line.
    func parseM3UContent(_ content: String) -> [String] {
        let text = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(M3UFormat.commentPrefix) }
    }
    
    private func generateUniquePlaylistName(baseName: String, existingNames: Set<String>) -> String {
        guard existingNames.contains(baseName.lowercased()) else {
            return baseName
        }
        
        let baseNameLower = baseName.lowercased()
        let highestNumber = existingNames.reduce(1) { currentMax, name in
            guard name.hasPrefix(baseNameLower + " ") else { return currentMax }
            let suffix = String(name.dropFirst(baseNameLower.count + 1))
            return max(currentMax, Int(suffix) ?? 0)
        }
        
        return "\(baseName) \(highestNumber + 1)"
    }

    /// The regular playlist an auto-imported M3U updates: same name,
    /// case-insensitive. Smart playlists are never matched.
    private func findExistingRegularPlaylist(named name: String) async -> Playlist? {
        await MainActor.run {
            playlists.first {
                $0.type == .regular && $0.name.lowercased() == name.lowercased()
            }
        }
    }

    /// Replace an imported playlist's order and composition with a fresh M3U
    /// read, in memory and in the database. Runs on the main actor: mutates
    /// `playlists` like `createPlaylist` does for the create path.
    private func replaceImportedPlaylist(_ playlist: Playlist, with tracks: [Track]) {
        var updated = playlist
        updated.tracks = tracks
        updated.trackCount = tracks.count
        updated.dateModified = Date()
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[index] = updated
        }
        Task {
            do {
                if let dbManager = libraryManager?.databaseManager {
                    try await dbManager.savePlaylistAsync(updated)
                }
            } catch {
                Logger.error("Failed to update imported playlist '\(updated.name)': \(error)")
            }
        }
    }
}
