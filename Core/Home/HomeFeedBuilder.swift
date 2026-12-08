//
// HomeFeedBuilder (Core)
//
// Pure, deterministic ranking for offline Home shelves (Heavy Rotation,
// Recently Added, Rediscover, and Favorite Artists) derived from local track
// signals (`playCount`, `lastPlayedDate`, `dateAdded`, `isFavorite`).
//

import Foundation

struct HomeTrackSignal: Sendable, Hashable {
    let albumId: Int64?
    let artistName: String
    let playCount: Int
    let lastPlayedDate: Date?
    let dateAdded: Date?
    let isFavorite: Bool
}

enum HomeFeedBuilder {
    private struct AlbumActivityBucket {
        var plays = 0
        var favorites = 0
        var earliestPlay: Date?
        var latestPlay: Date?
    }

    private static func aggregateActivity(
        from tracks: [HomeTrackSignal],
        excluding: Set<Int64>
    ) -> [Int64: AlbumActivityBucket] {
        var buckets: [Int64: AlbumActivityBucket] = [:]
        for track in tracks {
            guard let albumId = track.albumId, !excluding.contains(albumId) else { continue }
            var bucket = buckets[albumId] ?? AlbumActivityBucket()
            bucket.plays += max(0, track.playCount)
            if track.isFavorite { bucket.favorites += 1 }
            if let played = track.lastPlayedDate,
               bucket.latestPlay.map({ played > $0 }) ?? true {
                bucket.latestPlay = played
            }
            buckets[albumId] = bucket
        }
        return buckets
    }

    /// Albums ranked by total play count (with favorite tie-break), excluding
    /// albums with zero plays.
    static func heavyRotationAlbumIDs(
        from tracks: [HomeTrackSignal],
        excluding: Set<Int64> = [],
        limit: Int = 10
    ) -> [Int64] {
        guard limit > 0 else { return [] }
        return aggregateActivity(from: tracks, excluding: excluding)
            .filter { $0.value.plays > 0 }
            .sorted { lhs, rhs in
                if lhs.value.plays != rhs.value.plays { return lhs.value.plays > rhs.value.plays }
                if lhs.value.favorites != rhs.value.favorites { return lhs.value.favorites > rhs.value.favorites }
                let lhsDate = lhs.value.latestPlay ?? .distantPast
                let rhsDate = rhs.value.latestPlay ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    /// Albums ordered by their newest `dateAdded` timestamp.
    static func recentlyAddedAlbumIDs(
        from tracks: [HomeTrackSignal],
        limit: Int = 10
    ) -> [Int64] {
        guard limit > 0 else { return [] }
        var newestByAlbum: [Int64: Date] = [:]
        for track in tracks {
            guard let albumId = track.albumId, let added = track.dateAdded else { continue }
            if let existing = newestByAlbum[albumId], existing >= added { continue }
            newestByAlbum[albumId] = added
        }

        return newestByAlbum
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key > rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    /// Loved albums (favorites or repeated plays) not played within `staleDays`
    /// of `now`, ranked by affinity so forgotten favorites surface first.
    static func rediscoverAlbumIDs(
        from tracks: [HomeTrackSignal],
        now: Date,
        staleDays: Int = 14,
        excluding: Set<Int64> = [],
        limit: Int = 8
    ) -> [Int64] {
        guard limit > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(max(1, staleDays)) * 86_400)
        return aggregateActivity(from: tracks, excluding: excluding)
            .filter { _, bucket in isRediscoverEligible(bucket, cutoff: cutoff) }
            .sorted { lhs, rhs in isHigherRediscoverPriority(lhs, rhs) }
            .prefix(limit)
            .map(\.key)
    }

    private static func isRediscoverEligible(_ bucket: AlbumActivityBucket, cutoff: Date) -> Bool {
        guard bucket.favorites > 0 || bucket.plays >= 2 else { return false }
        guard let latest = bucket.latestPlay else { return bucket.favorites > 0 }
        return latest < cutoff
    }

    private static func isHigherRediscoverPriority(
        _ lhs: (key: Int64, value: AlbumActivityBucket),
        _ rhs: (key: Int64, value: AlbumActivityBucket)
    ) -> Bool {
        let lhsScore = lhs.value.favorites * 3 + lhs.value.plays
        let rhsScore = rhs.value.favorites * 3 + rhs.value.plays
        if lhsScore != rhsScore { return lhsScore > rhsScore }
        let lhsDate = lhs.value.latestPlay ?? .distantPast
        let rhsDate = rhs.value.latestPlay ?? .distantPast
        if lhsDate != rhsDate { return lhsDate < rhsDate }
        return lhs.key < rhs.key
    }

    /// Artists ranked by listening affinity (`playCount + favorites * 4`),
    /// falling back to library track count when nothing has been played yet.
    static func topArtistNames(
        from tracks: [HomeTrackSignal],
        unknownPlaceholder: String = "Unknown Artist",
        limit: Int = 10
    ) -> [String] {
        guard limit > 0 else { return [] }

        struct Bucket {
            var affinity = 0
            var trackCount = 0
        }

        var buckets: [String: Bucket] = [:]
        for track in tracks {
            let trimmed = track.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed != unknownPlaceholder,
                  trimmed.caseInsensitiveCompare("Various Artists") != .orderedSame else {
                continue
            }
            var bucket = buckets[trimmed] ?? Bucket()
            bucket.affinity += max(0, track.playCount) + (track.isFavorite ? 4 : 0)
            bucket.trackCount += 1
            buckets[trimmed] = bucket
        }

        return buckets
            .sorted { lhs, rhs in
                if lhs.value.affinity != rhs.value.affinity {
                    return lhs.value.affinity > rhs.value.affinity
                }
                if lhs.value.trackCount != rhs.value.trackCount {
                    return lhs.value.trackCount > rhs.value.trackCount
                }
                return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
            }
            .prefix(limit)
            .map(\.key)
    }
}
