//
// Folder counting, cheap mtime-based diffing, and single-pass enumeration
// used by DatabaseManager's folder scanner.
//

import Darwin
import Foundation
import GRDB

/// Result of a single-pass folder enumeration.
struct FolderEnumerationResult {
    let musicFiles: [URL]
    let unsupportedFiles: [(url: URL, extension: String)]
    let artworkMap: [URL: Data]
    let artworkPaths: [URL: URL]   // directory -> artwork file URL (for deferred loading on slow FS)
    let failedPaths: [String]
}

extension DatabaseManager {
    func countFilesInFolder(_ folder: Folder, supportedExtensions: [String]) async -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: folder.url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return 0 }

        var count = 0
        while let fileURL = enumerator.nextObject() as? URL {
            let ext = fileURL.pathExtension.lowercased()
            guard !ext.isEmpty, supportedExtensions.contains(ext),
                  let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true,
                  FileManager.default.isReadableFile(atPath: fileURL.path) else {
                continue
            }
            count += 1
        }
        return count
    }

    /// Cheap change detection for reconciliation: enumerates audio file names and
    /// modification dates under `root` and compares them against the database
    /// without reading file contents, decoding metadata, or touching artwork.
    /// Returns the new or modified files, or nil when the check itself failed
    /// and only a full scan can tell.
    func changedLibraryFiles(in root: URL) async -> [URL]? {
        let checkStart = Date()
        defer {
            let elapsedMs = Date().timeIntervalSince(checkStart) * 1000
            Logger.info(String(format: "changedLibraryFiles took %.0f ms", elapsedMs))
        }

        guard let stored = await loadStoredTrackMtimes() else { return nil }
        return changedFiles(from: root, storedMtimes: stored)
    }

    private func loadStoredTrackMtimes() async -> [String: TimeInterval]? {
        do {
            return try await dbQueue.read { db in
                var result: [String: TimeInterval] = [:]
                let rows = try Row.fetchCursor(
                    db,
                    sql: "SELECT path, (julianday(date_modified) - 2440587.5) * 86400.0 AS mtime FROM tracks"
                )
                while let row = try rows.next() {
                    result[row["path"]] = row["mtime"] ?? 0
                }
                return result
            }
        } catch {
            Logger.error("Failed to read stored track timestamps: \(error)")
            return nil
        }
    }

    private func changedFiles(from root: URL, storedMtimes stored: [String: TimeInterval]) -> [URL]? {
        let supportedExtensions = Set(AudioFormat.supportedExtensions.map { $0.lowercased() })
        let rootPath = root.standardizedFileURL.path
        let prefixLength = rootPath.utf8.count + (rootPath.hasSuffix("/") ? 0 : 1)
        let stream = rootPath.withCString { path -> UnsafeMutablePointer<FTS>? in
            var roots: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
            defer { free(roots[0]) }
            return fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil)
        }
        guard let stream else {
            Logger.error("Failed to enumerate library root: \(root.path)")
            return nil
        }
        defer { fts_close(stream) }

        var changed: [URL] = []

        while let entry = fts_read(stream) {
            if ftsEntryIndicatesChange(
                entry,
                stream: stream,
                prefixLength: prefixLength,
                supportedExtensions: supportedExtensions,
                stored: stored
            ) {
                changed.append(URL(fileURLWithPath: String(cString: entry.pointee.fts_path)))
            }
        }
        return changed
    }

    /// Cover files (`cover.jpg` and the like) in the given directories.
    func folderArtworkPaths(in directories: Set<URL>) -> [URL: URL] {
        directories.reduce(into: [:]) { result, directory in
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            result[directory] = files.first {
                AlbumArtFormat.knownFilenames.contains($0.deletingPathExtension().lastPathComponent)
                    && AlbumArtFormat.isSupported($0.pathExtension.lowercased())
            }
        }
    }

    private func ftsEntryIndicatesChange(
        _ entry: UnsafeMutablePointer<FTSENT>,
        stream: UnsafeMutablePointer<FTS>,
        prefixLength: Int,
        supportedExtensions: Set<String>,
        stored: [String: TimeInterval]
    ) -> Bool {
        let info = Int32(entry.pointee.fts_info)
        let fullPath = String(cString: entry.pointee.fts_path)
        let nameStart = fullPath.lastIndex(of: "/").map(fullPath.index(after:)) ?? fullPath.startIndex
        if entry.pointee.fts_level > 0, fullPath[nameStart...].hasPrefix(".") {
            if info == FTS_D { fts_set(stream, entry, Int32(FTS_SKIP)) }
            return false
        }
        let isFileOrBroken = info == FTS_F || info == FTS_SL || info == FTS_NS
        guard isFileOrBroken,
              let dot = fullPath.lastIndex(of: "."),
              supportedExtensions.contains(fullPath[fullPath.index(after: dot)...].lowercased()) else { return false }
        guard info != FTS_NS, let fileInfo = entry.pointee.fts_statp?.pointee else {
            Logger.error("Failed to read modification date: \(fullPath)")
            return true
        }
        let path = String(fullPath.utf8.dropFirst(prefixLength)) ?? fullPath
        guard let storedDate = stored[path] else {
            Logger.info("Library differs: new file \(path)")
            return true
        }
        return diskMtimeChanged(path: path, fileInfo: fileInfo, storedDate: storedDate)
    }

    private func diskMtimeChanged(path: String, fileInfo: stat, storedDate: TimeInterval) -> Bool {
        let diskDate = TimeInterval(fileInfo.st_mtimespec.tv_sec) + TimeInterval(fileInfo.st_mtimespec.tv_nsec) / 1_000_000_000
        let difference = abs(diskDate - storedDate)
        guard difference <= TimeConstants.filesystemMtimeTolerance else {
            Logger.info(String(format: "Library differs: mtime %@ disk=%.3f stored=%.3f delta=%.3f", path, diskDate, storedDate, difference))
            return true
        }
        return false
    }

    // MARK: - Single-Pass Enumeration

    private struct FolderEnumerationAccumulator {
        var musicFiles: [URL] = []
        var unsupportedFiles: [(url: URL, extension: String)] = []
        var artworkMap: [URL: Data] = [:]
        var artworkPaths: [URL: URL] = [:]
        var directoriesWithArtwork: Set<URL> = []
        var musicPaths: Set<String> = []
        var failedPaths: [String] = []
    }

    func enumerateFolderContents(
        from folderURL: URL,
        supportedExtensions: [String],
        deferArtworkLoading: Bool = false
    ) throws -> FolderEnumerationResult {
        try verifyReadableDirectory(folderURL, message: "Folder is unavailable or unreadable")

        var acc = FolderEnumerationAccumulator()
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                acc.failedPaths.append(url.path)
                Logger.warning("Failed to enumerate \(url.path): \(error)")
                return true
            }
        ) else {
            throw DatabaseError.scanFailed("Unable to enumerate folder contents")
        }

        while let fileURL = enumerator.nextObject() as? URL {
            processEnumeratedFile(fileURL, supportedExtensions: supportedExtensions, deferArtworkLoading: deferArtworkLoading, into: &acc)
        }

        try verifyReadableDirectory(folderURL, message: "Folder became unavailable during scanning")
        return FolderEnumerationResult(
            musicFiles: acc.musicFiles,
            unsupportedFiles: acc.unsupportedFiles,
            artworkMap: acc.artworkMap,
            artworkPaths: acc.artworkPaths,
            failedPaths: acc.failedPaths
        )
    }

    private func verifyReadableDirectory(_ folderURL: URL, message: String) throws {
        let values: URLResourceValues
        do {
            values = try folderURL.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
        } catch {
            throw DatabaseError.scanFailed(message)
        }
        guard values.isDirectory == true, values.isReadable == true else {
            throw DatabaseError.scanFailed(message)
        }
    }

    private func processEnumeratedFile(
        _ fileURL: URL,
        supportedExtensions: [String],
        deferArtworkLoading: Bool,
        into acc: inout FolderEnumerationAccumulator
    ) {
        let fileExtension = fileURL.pathExtension.lowercased()
        let filename = fileURL.deletingPathExtension().lastPathComponent
        let isSupportedAudio = supportedExtensions.contains(fileExtension)
        let isArtwork = AlbumArtFormat.knownFilenames.contains(filename) && AlbumArtFormat.isSupported(fileExtension)
        let isUnsupportedAudio = AudioFormat.isNotSupported(fileExtension)
        guard isSupportedAudio || isArtwork || isUnsupportedAudio else { return }

        guard isRegularEnumeratedFile(fileURL, into: &acc), !fileExtension.isEmpty else { return }

        if isSupportedAudio {
            recordSupportedAudio(fileURL, into: &acc)
        } else if isUnsupportedAudio {
            acc.unsupportedFiles.append((url: fileURL, extension: fileExtension))
            Logger.info("Skipped unsupported audio file: \(fileURL.lastPathComponent) (.\(fileExtension))")
        }

        if isArtwork {
            recordFolderArtwork(fileURL, deferArtworkLoading: deferArtworkLoading, into: &acc)
        }
    }

    private func isRegularEnumeratedFile(_ fileURL: URL, into acc: inout FolderEnumerationAccumulator) -> Bool {
        do {
            return try fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        } catch {
            acc.failedPaths.append(fileURL.path)
            Logger.warning("Failed to inspect \(fileURL.path): \(error)")
            return false
        }
    }

    private func recordSupportedAudio(_ fileURL: URL, into acc: inout FolderEnumerationAccumulator) {
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            acc.failedPaths.append(fileURL.path)
            Logger.warning("Audio file is unreadable: \(fileURL.path)")
            return
        }
        let path = fileURL.path
        if acc.musicPaths.insert(path).inserted {
            acc.musicFiles.append(fileURL)
        } else {
            Logger.warning("Skipping duplicate normalized file path while scanning: \(path)")
        }
    }

    private func recordFolderArtwork(
        _ fileURL: URL,
        deferArtworkLoading: Bool,
        into acc: inout FolderEnumerationAccumulator
    ) {
        let directory = fileURL.deletingLastPathComponent()
        guard acc.directoriesWithArtwork.insert(directory).inserted else { return }
        if deferArtworkLoading {
            acc.artworkPaths[directory] = fileURL
            return
        }
        guard let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return }
        if size > AlbumArtFormat.maxArtworkSize {
            Logger.warning("Skipping oversized artwork: \(fileURL.lastPathComponent) (\(size) bytes)")
        } else if let data = try? Data(contentsOf: fileURL) {
            acc.artworkMap[directory] = ImageUtils.compressImage(from: data, source: fileURL.path) ?? data
        } else {
            // Retry lazily during metadata extraction and preserve existing art if that also fails.
            acc.artworkPaths[directory] = fileURL
        }
    }
}
