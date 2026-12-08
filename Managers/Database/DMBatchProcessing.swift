//
//  DMBatchProcessing.swift
//  Petrichor
//
//  Batch chunk extraction, database write batching, and scan progress reporting.
//

import Foundation
import GRDB

/// Lazily loads and caches artwork from file paths for deferred artwork loading on slow filesystems
actor LazyArtworkLoader {
    private let artworkPaths: [URL: URL]
    private var cache: [URL: Data] = [:]

    init(artworkPaths: [URL: URL]) {
        self.artworkPaths = artworkPaths
    }

    func getArtwork(for directory: URL) -> Data? {
        if let cached = cache[directory] {
            return cached
        }

        guard let fileURL = artworkPaths[directory],
              let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            return nil
        }

        if size > AlbumArtFormat.maxArtworkSize {
            Logger.warning("Skipping oversized artwork: \(fileURL.lastPathComponent) (\(size) bytes)")
            return nil
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }

        let compressed = ImageUtils.compressImage(from: data, source: fileURL.path) ?? data
        cache[directory] = compressed
        return compressed
    }
}

struct TrackBatchContext {
    let artworkMap: [URL: Data]
    let hardRefresh: Bool
    let existingTracksByPath: [String: Track]
    let albumIdsMissingArtwork: Set<Int64>
    let lazyArtwork: LazyArtworkLoader?
    let artworkCache: ArtworkCompressionCache
}

private struct ChunkWriteBatch {
    var new: [(FullTrack, TrackMetadata)] = []
    var update: [(FullTrack, TrackMetadata)] = []
    var skipped = 0
}

extension DatabaseManager {
    func processBatch(
        _ batch: [(url: URL, folderId: Int64)],
        artworkMap: [URL: Data] = [:],
        artworkPaths: [URL: URL] = [:],
        hardRefresh: Bool = false,
        existingTracksByPath: [String: Track] = [:],
        albumIdsMissingArtwork: Set<Int64> = [],
        scanState: ScanState? = nil,
        folderName: String? = nil,
        totalFilesInFolder: Int? = nil,
        globalScanState: GlobalScanState? = nil
    ) async throws {
        let chunkSize = 100
        let maxConcurrent = max(4, ProcessInfo.processInfo.activeProcessorCount)
        Logger.info("Processing batch of \(batch.count) files in chunks of \(chunkSize), up to \(maxConcurrent) concurrent")

        for chunk in batch.chunked(into: chunkSize) {
            let context = TrackBatchContext(
                artworkMap: artworkMap,
                hardRefresh: hardRefresh,
                existingTracksByPath: existingTracksByPath,
                albumIdsMissingArtwork: albumIdsMissingArtwork,
                lazyArtwork: artworkPaths.isEmpty ? nil : LazyArtworkLoader(artworkPaths: artworkPaths),
                artworkCache: ArtworkCompressionCache()
            )
            let results = try await extractTrackChunk(chunk, maxConcurrent: maxConcurrent, context: context)
            let partitioned = partitionTrackResults(results)
            try await writeTrackChunk(partitioned)

            await updateScanProgress(
                processedCount: partitioned.new.count + partitioned.update.count + partitioned.skipped,
                newTracksCount: partitioned.new.count,
                scanState: scanState,
                folderName: folderName,
                totalFilesInFolder: totalFilesInFolder,
                globalScanState: globalScanState
            )
        }
        Logger.info("Batch processing complete")
    }

    private func extractTrackChunk(
        _ chunk: [(url: URL, folderId: Int64)],
        maxConcurrent: Int,
        context: TrackBatchContext
    ) async throws -> [(URL, TrackProcessResult)] {
        try await withThrowingTaskGroup(of: (URL, TrackProcessResult).self) { group in
            var chunkResults: [(URL, TrackProcessResult)] = []
            chunkResults.reserveCapacity(chunk.count)
            var iterator = chunk.makeIterator()

            func addTask(for item: (url: URL, folderId: Int64)) {
                group.addTask { [weak self] in
                    guard let self else { return (item.url, .skipped) }
                    return await self.processFile(item.url, folderId: item.folderId, context: context)
                }
            }

            for _ in 0..<maxConcurrent {
                guard let item = iterator.next() else { break }
                addTask(for: item)
            }
            while let result = try await group.next() {
                chunkResults.append(result)
                if let item = iterator.next() {
                    addTask(for: item)
                }
            }
            return chunkResults
        }
    }

    private func partitionTrackResults(_ results: [(URL, TrackProcessResult)]) -> ChunkWriteBatch {
        var batch = ChunkWriteBatch()
        for (_, trackResult) in results {
            switch trackResult {
            case let .new(track, metadata):
                batch.new.append((track, metadata))
            case let .update(track, metadata):
                batch.update.append((track, metadata))
            case .skipped:
                batch.skipped += 1
            }
        }
        return batch
    }

    private func writeTrackChunk(_ batch: ChunkWriteBatch) async throws {
        try await dbQueue.write { db in
            let cache = ScanLookupCache()
            for (track, metadata) in batch.new {
                do {
                    try self.processNewTrack(track, metadata: metadata, in: db, cache: cache)
                } catch {
                    Logger.error("Failed to add new track \(track.title): \(error)")
                }
            }
            for (track, metadata) in batch.update {
                do {
                    try self.processUpdatedTrack(track, metadata: metadata, in: db, cache: cache)
                } catch {
                    Logger.error("Failed to update track \(track.title): \(error)")
                }
            }
        }
    }

    private func updateScanProgress(
        processedCount: Int,
        newTracksCount: Int,
        scanState: ScanState?,
        folderName: String?,
        totalFilesInFolder: Int?,
        globalScanState: GlobalScanState?
    ) async {
        guard let scanState, let folderName else { return }
        await scanState.incrementProcessed(by: processedCount)

        if let globalScanState {
            await globalScanState.incrementProcessed(by: processedCount)
            await globalScanState.incrementTracksAdded(by: newTracksCount)
            let progress = await globalScanState.getProgress()
            let status = progress.total > 0
                ? "Processing: \(progress.processed)/\(progress.total) files"
                : "Processing: \(progress.processed) files"
            await scanActivity.updateStatus(status)
            await publishGlobalProgress(progress)
        } else if let totalFilesInFolder {
            let currentProcessed = await scanState.getProcessedCount()
            await MainActor.run {
                self.scanActivity.scanStatusMessage = "Processing: \(currentProcessed)/\(totalFilesInFolder) files in \(folderName)"
            }
        }
    }

    @MainActor
    private func publishGlobalProgress(_ progress: GlobalScanProgress) {
        let detail = scanProgressDetail(progress)
        NotificationManager.shared.updateActivityProgress(
            current: progress.processed,
            total: progress.total > 0 ? progress.total : progress.processed,
            detail: detail
        )
        if progress.isInitial {
            NotificationCenter.default.post(name: .checkInitialScanThreshold, object: nil)
        }
    }
}
