import AppKit
import ImageIO
import os

// MARK: - Track Artwork Cache

/// Row artwork for the track table and queue, keyed by album when available,
/// downsampled directly via ImageIO, single-flight coalesced per key, and
/// ref-counted so cancelling the last waiter skips queued decodes.
final class TrackArtworkCache: @unchecked Sendable {
    static let shared = TrackArtworkCache()

    private struct InFlightEntry {
        let id: UUID
        let task: Task<PlatformImage?, Never>
        var waiters: Int
    }

    private let cache = NSCache<NSString, PlatformImage>()
    private let inFlight = OSAllocatedUnfairLock<[String: InFlightEntry]>(initialState: [:])
    private let loadQueue: OperationQueue

    private static let pixelSize = Int(ViewDefaults.listArtworkSize * 2)
    private static let bytesPerImage = pixelSize * pixelSize * 4

    init(maxConcurrentLoads: Int = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) {
        cache.countLimit = 500
        cache.totalCostLimit = 32 * 1024 * 1024
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, maxConcurrentLoads)
        queue.qualityOfService = .utility
        loadQueue = queue
    }

    func cacheKeyString(for track: Track) -> String {
        if let albumId = track.albumId {
            return "\(ArtworkCacheKey.album(albumId))-trackCell"
        }
        return "\(track.trackId.map(ArtworkCacheKey.track) ?? track.url.path)-trackCell"
    }

    private func cacheKey(for track: Track) -> NSString {
        cacheKeyString(for: track) as NSString
    }

    func getCachedImage(for track: Track) -> PlatformImage? {
        cache.object(forKey: cacheKey(for: track))
    }

    func inFlightWaiterCount(for track: Track) -> Int {
        inFlight.withLock { $0[cacheKeyString(for: track)]?.waiters ?? 0 }
    }

    /// Reads the lightweight album thumbnail first and falls back to full artwork
    /// only when the thumbnail column is not yet populated.
    static func loadListArtworkData(for track: Track, database: DatabaseManager) -> Data? {
        if let albumId = track.albumId,
           let thumbnail = database.getAlbumArtworkThumbnail(albumId: albumId) {
            return thumbnail
        }
        return database.getArtworkData(albumId: track.albumId, trackId: track.trackId)
    }

    func loadImage(for track: Track, artworkLoader: (@Sendable () -> Data?)? = nil) async -> PlatformImage? {
        guard !Task.isCancelled else { return nil }
        let keyString = cacheKeyString(for: track)
        let key = keyString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let entry = acquireInFlight(for: track, keyString: keyString, key: key, artworkLoader: artworkLoader)
        let released = OSAllocatedUnfairLock(initialState: false)
        let release: @Sendable (Bool) -> Void = { [weak self] cancelIfLast in
            let shouldRelease = released.withLock { done -> Bool in
                guard !done else { return false }
                done = true
                return true
            }
            guard shouldRelease else { return }
            self?.releaseInFlight(keyString: keyString, entryID: entry.id, cancelIfLast: cancelIfLast)
        }

        return await withTaskCancellationHandler {
            defer { release(false) }
            return await entry.task.value
        } onCancel: {
            release(true)
        }
    }

    private func acquireInFlight(
        for track: Track,
        keyString: String,
        key: NSString,
        artworkLoader: (@Sendable () -> Data?)?
    ) -> InFlightEntry {
        inFlight.withLock { entries in
            if var existing = entries[keyString], existing.waiters > 0 {
                existing.waiters += 1
                entries[keyString] = existing
                return existing
            }
            let entryID = UUID()
            let task = makeLoadTask(for: track, keyString: keyString, entryID: entryID, key: key, artworkLoader: artworkLoader)
            let created = InFlightEntry(id: entryID, task: task, waiters: 1)
            entries[keyString] = created
            return created
        }
    }

    private func releaseInFlight(keyString: String, entryID: UUID, cancelIfLast: Bool) {
        let taskToCancel: Task<PlatformImage?, Never>? = inFlight.withLock { entries in
            guard var current = entries[keyString], current.id == entryID else { return nil }
            current.waiters -= 1
            if current.waiters <= 0 {
                entries.removeValue(forKey: keyString)
                return cancelIfLast ? current.task : nil
            }
            entries[keyString] = current
            return nil
        }
        taskToCancel?.cancel()
    }

    private func makeLoadTask(
        for track: Track,
        keyString: String,
        entryID: UUID,
        key: NSString,
        artworkLoader: (@Sendable () -> Data?)?
    ) -> Task<PlatformImage?, Never> {
        Task<PlatformImage?, Never> { [self] in
            defer {
                inFlight.withLock { entries in
                    if entries[keyString]?.id == entryID {
                        entries.removeValue(forKey: keyString)
                    }
                }
            }
            guard !Task.isCancelled else { return nil }
            return await loadQueue.renderArtwork { [self] in
                if let cached = cache.object(forKey: key) {
                    return cached
                }
                guard let data = track.displayArtwork ?? artworkLoader?(),
                      let downsampled = Self.downsample(data, maxPixelSize: Self.pixelSize) else {
                    return nil
                }
                let size = NSSize(width: ViewDefaults.listArtworkSize, height: ViewDefaults.listArtworkSize)
                let result = NSImage(cgImage: downsampled, size: size)
                cache.setObject(result, forKey: key, cost: Self.bytesPerImage)
                return result
            }
        }
    }

    private static func downsample(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
