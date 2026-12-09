//
// JSONLPlaybackJournal
//
// Writer for the PlaybackJournal seam on both platforms. Each event is
// appended as soon as it is recorded, so the sync job finds it even while the
// app stays open; iOS flushes again on backgrounding to retry a failed write.
//

import Foundation

@MainActor
final class JSONLPlaybackJournal: PlaybackJournal {
    private var pending: [PlaybackJournalEvent] = []
    private var flushTask: Task<Void, Never>?
    private let fixedFileURL: URL?
    private let defaultsSuiteName: String?

    init(fileURL: URL? = nil, defaultsSuiteName: String? = nil) {
        self.fixedFileURL = fileURL
        self.defaultsSuiteName = defaultsSuiteName
    }

    func trackPlayed(relativePath: String, at date: Date) {
        record(.played(path: relativePath, at: date))
    }

    func favoriteChanged(relativePath: String, value: Bool, at date: Date) {
        record(.favorite(path: relativePath, value: value, at: date))
    }

    func discoverHeard(relativePath: String, at date: Date) {
        record(.discoverHeard(path: relativePath, at: date))
    }

    func discoverShown(relativePaths: [String], at date: Date) {
        let events = relativePaths
            .filter { !$0.isEmpty }
            .map { PlaybackJournalEvent.discoverShown(path: $0, at: date) }
        guard !events.isEmpty else { return }
        pending.append(contentsOf: events)
        Task { await flush() }
    }

    private func record(_ event: PlaybackJournalEvent) {
        guard !event.path.isEmpty else { return }
        pending.append(event)
        Task { await flush() }
    }

    func flush() async {
        // A write in flight may fail and requeue its batch, so look again after it.
        while let flushTask {
            await flushTask.value
        }
        guard !pending.isEmpty else { return }
        let task = Task {
            defer { flushTask = nil }
            await writePendingEvents()
        }
        flushTask = task
        await task.value
    }

    private func writePendingEvents() async {
        while !pending.isEmpty {
            let events = pending
            pending.removeAll()
            let fixedFileURL = fixedFileURL
            let defaultsSuiteName = defaultsSuiteName
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    Self.writeQueue.async {
                        continuation.resume(with: Result {
                            if let fixedFileURL {
                                try Self.write(events, to: fixedFileURL)
                            } else {
                                let store = defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
                                try PlaybackJournalFiles.withResolvedLocation(defaults: store) { location in
                                    try Self.write(events, to: location.outbox, coordinated: location.isSharedFolder)
                                }
                            }
                        })
                    }
                }
            } catch {
                // Keep the failed batch ahead of events recorded during its write.
                pending.insert(contentsOf: events, at: 0)
                Logger.error("PlaybackJournal flush failed: \(error)")
                return
            }
        }
    }

    // ponytail: one process-wide writer; per-file queues only if multiple journals need throughput.
    nonisolated private static let writeQueue = DispatchQueue(label: "petrichor.playback-journal.write")

    nonisolated private static func write(
        _ events: [PlaybackJournalEvent],
        to fileURL: URL,
        coordinated: Bool = false
    ) throws {
        if coordinated {
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forMerging, error: &coordinationError) { url in
                do {
                    try writeUnchecked(events, to: url)
                } catch {
                    writeError = error
                }
            }
            if let writeError { throw writeError }
            if let coordinationError { throw coordinationError }
        } else {
            try writeUnchecked(events, to: fileURL)
        }
    }

    nonisolated private static func writeUnchecked(
        _ events: [PlaybackJournalEvent],
        to fileURL: URL
    ) throws {
        let fileManager = FileManager()
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let payload = try events
            .map { try PlaybackJournalCodec.encodeLine($0) }
            .joined(separator: "\n") + "\n"
        let data = Data(payload.utf8)

        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forUpdating: fileURL)
            defer { try? handle.close() }
            let offset = try dropTornTail(of: handle)
            do {
                try handle.write(contentsOf: data)
            } catch {
                // A partial append must not become a duplicate batch on retry.
                try handle.truncate(atOffset: offset)
                throw error
            }
        } else {
            try data.write(to: fileURL, options: .atomic)
        }
    }

    /// A kill mid-append can leave a line without its newline. Appending after
    /// it would glue the next event onto the fragment and turn both into one
    /// malformed line, so the fragment is cut back to the last newline first.
    /// Returns the offset the next append starts at.
    nonisolated private static func dropTornTail(of handle: FileHandle) throws -> UInt64 {
        let end = try handle.seekToEnd()
        guard end > 0 else { return end }
        let newline = UInt8(ascii: "\n")
        var offset = end
        // Lines are a few hundred bytes; read backwards in small chunks.
        while offset > 0 {
            let chunkStart = offset - min(offset, 4_096)
            try handle.seek(toOffset: chunkStart)
            let chunk = try handle.read(upToCount: Int(offset - chunkStart)) ?? Data()
            if let index = chunk.lastIndex(of: newline) {
                let lineEnd = chunkStart + UInt64(index - chunk.startIndex) + 1
                if lineEnd == end { return end }
                try handle.truncate(atOffset: lineEnd)
                Logger.warning("PlaybackJournal dropped a torn line of \(end - lineEnd) bytes")
                return try handle.seekToEnd()
            }
            offset = chunkStart
        }
        try handle.truncate(atOffset: 0)
        Logger.warning("PlaybackJournal dropped a torn line of \(end) bytes")
        return try handle.seekToEnd()
    }
}
