import Foundation
import Testing
@testable import Petrichor

@Suite("HomeFeedBuilder & HomePinList")
struct HomeFeedBuilderTests {
    private struct LCG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
        mutating func nextInt(_ upperBound: Int) -> Int {
            Int(next() % UInt64(upperBound))
        }
    }

    @Test("Heavy rotation excludes unplayed albums and respects exclusions and limit", arguments: [1, 7, 42, 99])
    func heavyRotationInvariants(seed: UInt64) {
        var rng = LCG(state: seed)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var tracks: [HomeTrackSignal] = []
        for idx in 0..<80 {
            let albumId: Int64? = idx.isMultiple(of: 10) ? nil : Int64(1 + rng.nextInt(15))
            let plays = rng.nextInt(8)
            tracks.append(HomeTrackSignal(
                albumId: albumId,
                artistName: "Artist \(rng.nextInt(8))",
                playCount: plays,
                lastPlayedDate: plays > 0 ? now.addingTimeInterval(-Double(rng.nextInt(60)) * 86_400) : nil,
                dateAdded: now.addingTimeInterval(-Double(rng.nextInt(200)) * 86_400),
                isFavorite: rng.nextInt(5) == 0
            ))
        }

        let excluded: Set<Int64> = [1, 2]
        let ranked = HomeFeedBuilder.heavyRotationAlbumIDs(from: tracks, excluding: excluded, limit: 6)

        #expect(ranked.count <= 6)
        #expect(Set(ranked).count == ranked.count)
        #expect(Set(ranked).isDisjoint(with: excluded))

        let playsByAlbum = Dictionary(grouping: tracks.compactMap { t -> (Int64, Int)? in
            t.albumId.map { ($0, t.playCount) }
        }, by: \.0).mapValues { $0.reduce(0) { $0 + $1.1 } }

        for id in ranked {
            #expect((playsByAlbum[id] ?? 0) > 0)
        }
        for pair in zip(ranked, ranked.dropFirst()) {
            #expect((playsByAlbum[pair.0] ?? 0) >= (playsByAlbum[pair.1] ?? 0))
        }
    }

    @Test("Recently added orders albums strictly by newest track dateAdded", arguments: [3, 19, 77])
    func recentlyAddedOrdering(seed: UInt64) {
        var rng = LCG(state: seed)
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        var tracks: [HomeTrackSignal] = []
        for _ in 0..<60 {
            let albumId = Int64(1 + rng.nextInt(12))
            let added = rng.nextInt(6) == 0 ? nil : base.addingTimeInterval(Double(rng.nextInt(100)) * 3600)
            tracks.append(HomeTrackSignal(
                albumId: albumId,
                artistName: "Artist",
                playCount: 0,
                lastPlayedDate: nil,
                dateAdded: added,
                isFavorite: false
            ))
        }

        let ranked = HomeFeedBuilder.recentlyAddedAlbumIDs(from: tracks, limit: 8)
        #expect(ranked.count <= 8)
        #expect(Set(ranked).count == ranked.count)

        var maxDate: [Int64: Date] = [:]
        for track in tracks {
            guard let id = track.albumId, let date = track.dateAdded else { continue }
            maxDate[id] = max(maxDate[id] ?? .distantPast, date)
        }
        for pair in zip(ranked, ranked.dropFirst()) {
            #expect((maxDate[pair.0] ?? .distantPast) >= (maxDate[pair.1] ?? .distantPast))
        }
    }

    @Test("Rediscover surfaces only stale loved albums and excludes recently played ones")
    func rediscoverExcludesFreshPlays() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tracks = [
            // Fresh heavy album — must NOT appear in rediscover
            HomeTrackSignal(
                albumId: 1, artistName: "A", playCount: 20,
                lastPlayedDate: now.addingTimeInterval(-2 * 86_400), dateAdded: nil, isFavorite: true
            ),
            // Stale loved album — MUST appear first
            HomeTrackSignal(
                albumId: 2, artistName: "B", playCount: 10,
                lastPlayedDate: now.addingTimeInterval(-30 * 86_400), dateAdded: nil, isFavorite: true
            ),
            // Stale low-play non-favorite (only 1 play) — NOT loved enough
            HomeTrackSignal(
                albumId: 3, artistName: "C", playCount: 1,
                lastPlayedDate: now.addingTimeInterval(-40 * 86_400), dateAdded: nil, isFavorite: false
            ),
            // Never played favorite — MUST appear
            HomeTrackSignal(
                albumId: 4, artistName: "D", playCount: 0,
                lastPlayedDate: nil, dateAdded: nil, isFavorite: true
            )
        ]

        let result = HomeFeedBuilder.rediscoverAlbumIDs(from: tracks, now: now, staleDays: 14, limit: 5)
        #expect(result == [2, 4])
    }

    @Test("Top artists skips unknown placeholder and compilations")
    func topArtistsFiltering() {
        let tracks = [
            HomeTrackSignal(albumId: 1, artistName: "Unknown Artist", playCount: 99, lastPlayedDate: nil, dateAdded: nil, isFavorite: true),
            HomeTrackSignal(albumId: 2, artistName: "Various Artists", playCount: 99, lastPlayedDate: nil, dateAdded: nil, isFavorite: true),
            HomeTrackSignal(albumId: 3, artistName: "SALUKI", playCount: 5, lastPlayedDate: nil, dateAdded: nil, isFavorite: true),
            HomeTrackSignal(albumId: 4, artistName: "Zimmer90", playCount: 3, lastPlayedDate: nil, dateAdded: nil, isFavorite: false)
        ]

        let artists = HomeFeedBuilder.topArtistNames(from: tracks, limit: 5)
        #expect(artists == ["SALUKI", "Zimmer90"])
    }

    @Test("HomePinList caps at maxUserPins, stays deduplicated, and toggles cleanly", arguments: [1, 2, 3, 4, 5])
    func pinListInvariants(seed: UInt64) {
        var rng = LCG(state: seed)
        var list = HomePinList()
        let pool: [HomePin] = (0..<10).map { .album(Int64($0)) }

        for _ in 0..<40 {
            let candidate = pool[rng.nextInt(pool.count)]
            let wasPresent = list.contains(candidate)
            let isNowPinned = list.toggle(candidate)
            #expect(isNowPinned == !wasPresent)
            #expect(list.items.count <= HomePinList.maxUserPins)
            #expect(Set(list.items).count == list.items.count)
        }
    }
}
