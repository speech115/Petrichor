#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import Petrichor

@MainActor
@Suite("iOS scroll lookup and artwork cache")
struct IOSScrollAndCachePerfTests {
    @Test func albumLookupMatchesLinearScanSemantics() {
        let (albums, items) = makeAlbumFixture(count: 500)
        let lookup = LibraryNavigation.AlbumLookup(albums: albums)
        for item in items {
            let expected: AlbumEntity? = if let albumId = item.albumId {
                albums.first { $0.albumId == albumId }
            } else {
                albums.first { $0.name == item.name }
            }
            #expect(lookup.albumEntity(for: item)?.albumId == expected?.albumId)
        }
    }

    @Test func rowArtworkCacheClearsOnMemoryWarningAndPreservesBudget() {
        #expect(RowArtworkCache.defaultCountLimit == 500)
        #expect(RowArtworkCache.defaultTotalCostLimit == 64 * 1024 * 1024)

        let center = NotificationCenter()
        let cache = RowArtworkCache(notificationCenter: center)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let image = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }

        cache.setImage(image, forKey: "album:42")
        #expect(cache.image(forKey: "album:42") != nil)

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(cache.image(forKey: "album:42") == nil)
    }

    private func makeAlbumFixture(count: Int) -> ([AlbumEntity], [LibraryFilterItem]) {
        var albums: [AlbumEntity] = []
        albums.reserveCapacity(count)
        for index in 0..<count {
            let title = index.isMultiple(of: 50) ? "Duplicate Title" : "Album \(index)"
            albums.append(AlbumEntity(
                name: title,
                trackCount: 10,
                albumId: Int64(index + 1),
                year: "2024",
                artistName: "Artist \(index % 50)"
            ))
        }
        let items = albums.map {
            LibraryFilterItem(name: $0.name, count: $0.trackCount, filterType: .albums, albumId: $0.albumId)
        } + [LibraryFilterItem(name: "Duplicate Title", count: 10, filterType: .albums, albumId: nil)]
        return (albums, items)
    }
}
#endif
