import AppKit

// MARK: - Track Artwork Cache

/// Row artwork for the track table, decoded and scaled once per track.
final class TrackArtworkCache: @unchecked Sendable {
    static let shared = TrackArtworkCache()
    private let cache = NSCache<NSString, PlatformImage>()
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

    private func cacheKey(for track: Track) -> NSString {
        "\(track.trackId?.description ?? track.url.path)-trackCell" as NSString
    }

    func getCachedImage(for track: Track) -> PlatformImage? {
        cache.object(forKey: cacheKey(for: track))
    }

    func loadImage(for track: Track, artworkLoader: (() -> Data?)? = nil) async -> PlatformImage? {
        let key = cacheKey(for: track)

        if let cached = cache.object(forKey: key) {
            return cached
        }

        return await loadQueue.renderArtwork { [self] in
            // Re-check cache — another operation may have loaded it while queued
            if let cached = cache.object(forKey: key) {
                return cached
            }

            // Decode and resize via CGContext to avoid CGImageSource errors
            // under concurrent load from rapid scrolling. Playlist list rows
            // arrive without display-size BLOBs; use the thumbnail when present,
            // otherwise fetch the album/track artwork on demand.
            guard let data = track.displayArtwork ?? artworkLoader?(),
                  let platformImage = PlatformImage(data: data),
                  let cgImage = platformImage.cgImage else {
                return nil
            }

            let size = Self.pixelSize
            guard let context = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }

            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

            guard let resizedCG = context.makeImage() else { return nil }

            let result = NSImage(cgImage: resizedCG, size: NSSize(width: size, height: size))
            cache.setObject(result, forKey: key, cost: Self.bytesPerImage)
            return result
        }
    }
}
