//
// ArtworkTile (iOS)
//
// The artwork slot every list row and card shares: the image when the row
// carries artwork data, a rounded placeholder with a music note otherwise.
// Rows only differ in size and corner radius, so those are the parameters.
//
// Decoding happens off the main thread and the decoded image is cached by
// `cacheKey` (album id for list rows) so a row that scrolls back into view
// does not re-decode its JPEG/HEIC.
//
// A row with no artwork in hand can name a `loader`: it runs off the main
// thread only for the rows actually on screen. That is the path for tracks
// whose cover hangs off the track rather than an album — pulling those blobs
// into every list up front would carry tens of megabytes the list never shows.
//

import SwiftUI
import UIKit
import ImageIO

/// Database-backed artwork reads are safe to move to a detached task because
/// GRDB serializes access through its pool. The wrapper makes that guarantee
/// explicit instead of converting arbitrary view closures to `@Sendable`.
struct ArtworkDataLoader: @unchecked Sendable {
    private let load: () -> Data?

    init(_ load: @escaping () -> Data?) {
        self.load = load
    }

    func callAsFunction() -> Data? {
        load()
    }

    /// Stable cache key shared by list rows and Search's top result.
    static func cacheKey(albumId: Int64?, trackId: Int64?) -> String? {
        if let albumId { return ArtworkCacheKey.album(albumId) }
        return trackId.map(ArtworkCacheKey.track)
    }

    /// Lazy list artwork: album thumbnail first; if that column is still empty
    /// (migration incomplete), fall back to album then track display-size art.
    static func trackListArtwork(
        database: DatabaseManager,
        albumId: Int64?,
        trackId: Int64,
        hasDisplayArtwork: Bool
    ) -> ArtworkDataLoader? {
        guard !hasDisplayArtwork else { return nil }
        return ArtworkDataLoader {
            if let albumId,
               let thumbnail = database.getAlbumArtworkThumbnail(albumId: albumId) {
                return thumbnail
            }
            return database.getArtworkData(albumId: albumId, trackId: trackId)
        }
    }
}

struct ArtworkTile: View {
    let data: Data?
    /// Stable cache key (album id for list rows). Rows without one decode
    /// per appearance and are not cached.
    var cacheKey: String?
    var cornerRadius: CGFloat = 6
    /// Placeholder glyph size, following Dynamic Type. Capped at 36 so the
    /// icon never outgrows the smallest tile that hosts it (a 44 pt row).
    @ScaledMetric(relativeTo: .body)
    var iconSize: CGFloat = 16
    var placeholderIcon: String = Icons.musicNote
    /// Largest decoded edge in physical pixels. A 44-point row needs about
    /// 132 pixels on a 3x phone, not the source image's full dimensions.
    var maxPixelSize: CGFloat = 180
    /// Fetches the artwork for rows that arrive without any, called at most
    /// once per appearance and never on the main thread.
    var loader: ArtworkDataLoader?

    @State private var decodedImage: UIImage?
    @State private var decodedImageKey: String?

    private var sizedCacheKey: String? {
        versionedCacheKey(maxPixelSize: maxPixelSize)
    }

    /// O(1) sampled fingerprint over length + head/middle/tail bytes instead of
    /// hashing the entire JPEG buffer synchronously on the main actor.
    nonisolated static func dataCacheKey(_ data: Data) -> String {
        ArtworkCacheKey.data(data)
    }

    private func versionedCacheKey(maxPixelSize: CGFloat) -> String? {
        cacheKey.map { Self.sizedCacheKey($0, data: data, maxPixelSize: maxPixelSize) }
    }

    /// The decoded-image key for a tile showing `data` (nil when the tile
    /// fetches through its loader) under `cacheKey` at `maxPixelSize`.
    nonisolated static func sizedCacheKey(_ cacheKey: String, data: Data?, maxPixelSize: CGFloat) -> String {
        // The current track first arrives with a thumbnail and is enriched
        // with full artwork after audio starts. Keep those decoded images
        // distinct so the larger view cannot remain stuck on the thumbnail.
        let dataVersion = data.map { "#\($0.count)" } ?? ""
        return "\(cacheKey)\(dataVersion)@\(Int(maxPixelSize.rounded(.up)))"
    }

    /// Uses the same key as the rendered tile. The database read and codec
    /// run on GCD because ImageIO may block waiting on its own worker threads.
    static func prewarm(
        data: Data? = nil,
        cacheKey: String,
        maxPixelSize: CGFloat,
        loader: ArtworkDataLoader? = nil
    ) async {
        let key = sizedCacheKey(cacheKey, data: data, maxPixelSize: maxPixelSize)
        guard RowArtworkCache.shared.image(forKey: key) == nil, !Task.isCancelled else { return }
        // Someone is waiting on a prepared screen; utility QoS let launch-time
        // background reads and scans run ahead of it.
        let image: UIImage? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let image = (data ?? loader?()).flatMap { downsample($0, maxPixelSize: maxPixelSize) }
                continuation.resume(returning: image)
            }
        }
        guard !Task.isCancelled, let image else { return }
        RowArtworkCache.shared.setImage(image, forKey: key)
    }

    var body: some View {
        let currentKey = sizedCacheKey
        let taskKey = currentKey ?? data.map { "\(Self.dataCacheKey($0))@\(Int(maxPixelSize.rounded(.up)))" }

        Group {
            if let currentKey, let cached = RowArtworkCache.shared.image(forKey: currentKey) {
                artworkImage(cached)
            } else if decodedImageKey == taskKey, let decodedImage {
                artworkImage(decodedImage)
            } else if data != nil || loader != nil {
                placeholder.task(id: taskKey) {
                    await loadAndDecode(cacheKey: currentKey, taskKey: taskKey)
                }
            } else {
                placeholder
            }
        }
        // Reuse protection: when the row is re-bound to different artwork,
        // the state below resets to the placeholder instead of flashing the
        // previous track's image.
        .id(taskKey)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        // Covers sit next to (or above) text that already names the content;
        // VoiceOver / the AX audit skip the tile entirely.
        .accessibilityRepresentation { EmptyView() }
    }

    /// Single off-main hop: fetches raw bytes (when needed) and decodes via
    /// ImageIO on one GCD worker, avoiding an intermediate `@State`
    /// hop through raw `Data`.
    private func loadAndDecode(cacheKey: String?, taskKey: String?) async {
        guard !Task.isCancelled else { return }
        let inputData = data
        let inputLoader = loader
        let maxPixelSize = maxPixelSize
        // ImageIO's software HEVC decoder waits for its own dispatch work.
        // Blocking every cooperative executor thread here prevents that work
        // from running. GCD can provide the extra workers the codec needs.
        let image: UIImage? = await withCheckedContinuation { continuation in
            // The tile is on screen: utility work would queue behind scans.
            DispatchQueue.global(qos: .userInitiated).async {
                let raw = inputData ?? inputLoader?()
                continuation.resume(returning: raw.flatMap { Self.downsample($0, maxPixelSize: maxPixelSize) })
            }
        }
        guard !Task.isCancelled, let image else { return }
        if let cacheKey {
            RowArtworkCache.shared.setImage(image, forKey: cacheKey)
        }
        // No cross-fade: a 180ms opacity tween on decode fights Navigation
        // zoom and fullScreenCover zoom, and reads as hitch. Cache hits already
        // paint instantly.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            decodedImage = image
            decodedImageKey = taskKey
        }
    }

    nonisolated private static func downsample(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded(.up))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    /// `Image.resizable().aspectRatio(contentMode: .fill)` does not just draw
    /// past its frame — it *reports* the enlarged size as its own, so every
    /// clip and frame above it lands on the wrong rectangle and a wide cover
    /// spills over the row beside it. Anchoring the layout on `Color.clear`
    /// pins the reported size to whatever was proposed and clips the image to
    /// that, which is the only arrangement where the caller's frame holds.
    private func artworkImage(_ image: UIImage) -> some View {
        Color.clear
            .overlay {
                Image(uiImage: image)
                    .resizable().scaledToFill()
            }
            .clipped()
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            Image(systemName: placeholderIcon)
                .font(.system(size: min(iconSize, 36)))
                .foregroundColor(.secondary)
        }
    }
}
