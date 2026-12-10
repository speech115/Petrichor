import AppKit
import ImageIO
import os

// MARK: - Track Artwork Cache

/// Row artwork for the track table and queue, keyed by album when available,
/// downsampled directly via ImageIO, and single-flight coalesced per key.
final class TrackArtworkCache: @unchecked Sendable {
    static let shared = TrackArtworkCache()
    private let cache = NSCache<NSString, PlatformImage>()
    private let inFlight = OSAllocatedUnfairLock<[String: Task<PlatformImage?, Never>]>(initialState: [:])
    private let loadQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        queue.qualityOfService = .utility
        return queue
    }()

    private static let pixelSize = Int(ViewDefaults.listArtworkSize * 2)
    private static let bytesPerImage = pixelSize * pixelSize * 4

    init() {
        cache.countLimit = 500
        cache.totalCostLimit = 32 * 1024 * 1024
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
        let keyString = cacheKeyString(for: track)
        let key = keyString as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        let task: Task<PlatformImage?, Never> = inFlight.withLock { tasks in
            if let existing = tasks[keyString] {
                return existing
            }
            let created = makeLoadTask(for: track, keyString: keyString, key: key, artworkLoader: artworkLoader)
            tasks[keyString] = created
            return created
        }

        return await task.value
    }

    private func makeLoadTask(
        for track: Track,
        keyString: String,
        key: NSString,
        artworkLoader: (@Sendable () -> Data?)?
    ) -> Task<PlatformImage?, Never> {
        Task<PlatformImage?, Never> { [self] in
            defer { _ = inFlight.withLock { $0.removeValue(forKey: keyString) } }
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
