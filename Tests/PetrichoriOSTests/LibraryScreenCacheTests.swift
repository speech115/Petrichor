import Foundation
import Testing
@testable import Petrichor

/// The screen cache's snapshot store as screens see it through `trackList`
/// and `category`: a library revision drops everything, and the track lists
/// form an LRU bounded at 16 lists and 40 000 rows.
@MainActor
@Suite("LibraryScreenCache snapshots")
struct LibraryScreenCacheTests {
    private static func snapshot(rows count: Int) -> LibraryScreenCache.Tracks {
        let track = Track(url: URL(fileURLWithPath: "/Music/a.mp3"))
        return LibraryScreenCache.Tracks(rows: Array(repeating: track, count: count), sections: [])
    }

    private static let emptyCategory = LibraryScreenCache.Category(items: [], sections: [])

    @Test("A new library revision drops stored lists and categories")
    func revisionInvalidates() {
        let cache = LibraryScreenCache()
        cache.store(Self.snapshot(rows: 3), identity: "a", revision: 1)
        cache.store(Self.emptyCategory, type: .genres, revision: 1)

        #expect(cache.trackList("a", revision: 1)?.rows.count == 3)
        #expect(cache.category(.genres, revision: 1) != nil)
        #expect(cache.trackList("a", revision: 2) == nil)
        #expect(cache.category(.genres, revision: 2) == nil)
    }

    @Test("The seventeenth list evicts the least recently stored one; reads do not refresh")
    func countLimitEvictsLeastRecentlyStored() {
        let cache = LibraryScreenCache()
        for id in 0..<16 {
            cache.store(Self.snapshot(rows: 1), identity: id, revision: 1)
        }
        cache.store(Self.snapshot(rows: 1), identity: 0, revision: 1)
        _ = cache.trackList(1, revision: 1)
        cache.store(Self.snapshot(rows: 1), identity: 16, revision: 1)

        #expect(cache.trackList(0, revision: 1) != nil)
        #expect(cache.trackList(1, revision: 1) == nil)
        #expect((2...16).allSatisfy { cache.trackList($0, revision: 1) != nil })
    }

    @Test("Rows past the budget evict the oldest lists; an oversized list is not kept")
    func rowBudgetEvictsOldest() {
        let cache = LibraryScreenCache()
        cache.store(Self.snapshot(rows: 30_000), identity: "big", revision: 1)
        cache.store(Self.snapshot(rows: 10_000), identity: "fits", revision: 1)
        #expect(cache.trackList("big", revision: 1) != nil)

        cache.store(Self.snapshot(rows: 1), identity: "tips", revision: 1)
        #expect(cache.trackList("big", revision: 1) == nil)
        #expect(cache.trackList("fits", revision: 1) != nil)

        cache.store(Self.snapshot(rows: 40_001), identity: "huge", revision: 1)
        #expect(cache.trackList("huge", revision: 1) == nil)
        #expect(cache.trackList("fits", revision: 1) == nil)
        #expect(cache.trackList("tips", revision: 1) == nil)
    }

    @Test("Dropping track lists keeps categories and bumps the track revision")
    func invalidateTrackListsKeepsCategories() {
        let cache = LibraryScreenCache()
        cache.store(Self.snapshot(rows: 1), identity: "a", revision: 1)
        cache.store(Self.emptyCategory, type: .artists, revision: 1)
        let before = cache.trackRevision

        cache.invalidateTrackLists()

        #expect(cache.trackRevision == before + 1)
        #expect(cache.trackList("a", revision: 1) == nil)
        #expect(cache.category(.artists, revision: 1) != nil)
    }
}
