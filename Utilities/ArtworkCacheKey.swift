//
// ArtworkCacheKey
//
// Canonical cache-key builders for the artwork-derived caches: the row image
// cache (`RowArtworkCache` / `ArtworkTile`) and the dominant-color cache
// (`ImageUtils.colorCache`). The keys live in one place because `AlbumPage`
// deliberately matches the Now Playing color-cache key by string — a typo in
// one of these silently splits the two caches and loses the warm-cache hit.
//

import Foundation

enum ArtworkCacheKey {
    /// "album-<id>" — shared by the row image cache and the dominant-color cache.
    static func album(_ albumId: Int64) -> String { "album-\(albumId)" }

    /// "album-detail-<id>" — the album page's own header tile.
    static func albumDetail(_ albumId: Int64) -> String { "album-detail-\(albumId)" }

    /// "track-<id>" — for tracks whose cover hangs off the track, not an album.
    static func track(_ trackId: Int64) -> String { "track-\(trackId)" }

    /// "track-<id>" — the `Track.id` (String) form, for identity keyed on the
    /// stable id rather than the database row id.
    static func track(_ trackID: String) -> String { "track-\(trackID)" }

    /// The identity a `Track` uses for its cached colors: the album id when it
    /// has one, its own id otherwise.
    static func trackColorIdentity(albumId: Int64?, trackID: String) -> String {
        albumId.map(album) ?? track(trackID)
    }

    static func playlist(_ id: UUID) -> String { "playlist-\(id)" }
    static func artist(_ name: String) -> String { "artist-\(name)" }
    static func artistDetail(_ name: String) -> String { "artist-detail-\(name)" }
    static func trackInfo(_ trackId: Int64) -> String { "track-info-\(trackId)" }

    /// O(1) sampled fingerprint over byte count + head/middle/tail bytes instead
    /// of hashing an entire JPEG buffer synchronously on the main actor.
    static func data(_ data: Data) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        let count = data.count
        hash = (hash ^ UInt64(bitPattern: Int64(count))) &* prime

        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress, count > 0 else { return }
            let sample = 16
            if count <= sample * 3 {
                for index in 0..<count {
                    hash = (hash ^ UInt64(bytes[index])) &* prime
                }
            } else {
                let mid = (count - sample) / 2
                let tail = count - sample
                for offset in 0..<sample {
                    hash = (hash ^ UInt64(bytes[offset])) &* prime
                }
                for offset in 0..<sample {
                    hash = (hash ^ UInt64(bytes[mid + offset])) &* prime
                }
                for offset in 0..<sample {
                    hash = (hash ^ UInt64(bytes[tail + offset])) &* prime
                }
            }
        }
        return "artwork-data-\(count)-\(String(hash, radix: 16))"
    }
}
