//
// RowArtworkCache (iOS)
//
// Decoded-image cache for list row artwork (ticket 07). Rows key on the
// album id: list thumbnails are album art, and the id is stable across
// reloads, so the cache survives list rebuilds. Tracks without an albumId
// are not cached (rare; such rows fall back to a per-row decode).
//

import UIKit

@MainActor
final class RowArtworkCache {
    static let shared = RowArtworkCache()
    static let defaultCountLimit = 400
    static let defaultTotalCostLimit = 32 * 1024 * 1024

    private let cache = NSCache<NSString, UIImage>()
    nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    nonisolated(unsafe) private let notificationCenter: NotificationCenter

    init(
        countLimit: Int = RowArtworkCache.defaultCountLimit,
        totalCostLimit: Int = RowArtworkCache.defaultTotalCostLimit,
        notificationCenter: NotificationCenter = .default
    ) {
        self.notificationCenter = notificationCenter
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        memoryWarningObserver = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.removeAll()
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            notificationCenter.removeObserver(memoryWarningObserver)
        }
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: UIImage, forKey key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
