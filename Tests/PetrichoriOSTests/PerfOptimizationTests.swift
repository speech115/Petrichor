//
// PerfOptimizationTests
//
// Verifies the invariants behind the iOS tab-switch and playlist-open
// optimizations: metadata-only playlist catalog diffing, O(1) artwork
// fingerprinting, and fine-grained row playback observation.
//

import Foundation
import Testing
@testable import Petrichor

@Suite("iOS Perf Optimizations")
struct PerfOptimizationTests {
    private static func makeTrack(id: Int64, title: String) -> Track {
        var track = Track(url: URL(fileURLWithPath: "/music/\(id)-\(title).mp3"))
        track.trackId = id
        track.title = title
        track.artist = "Artist"
        track.album = "Album"
        track.duration = 180
        return track
    }

    @Test("PlaylistMetadataObservation ignores lazy tracks hydration")
    func metadataIgnoresLazyTrackHydration() {
        var cold = Playlist(name: "Roadtrip", tracks: [])
        cold.trackCount = 2
        cold.sortOrder = 0

        var hydrated = cold
        hydrated.tracks = [
            Self.makeTrack(id: 1, title: "One"),
            Self.makeTrack(id: 2, title: "Two"),
        ]

        #expect(PlaylistMetadataObservation.sameCatalogMetadata([cold], [hydrated]))

        // Renaming, changing count, or bumping dateModified must trigger an update.
        var renamed = hydrated
        renamed.name = "Roadtrip 2"
        #expect(!PlaylistMetadataObservation.sameCatalogMetadata([hydrated], [renamed]))

        var resized = hydrated
        resized.trackCount = 3
        #expect(!PlaylistMetadataObservation.sameCatalogMetadata([hydrated], [resized]))

        var touched = hydrated
        touched.dateModified = hydrated.dateModified.addingTimeInterval(60)
        #expect(!PlaylistMetadataObservation.sameCatalogMetadata([hydrated], [touched]))

        cold.sortOrder = 1
        #expect(!PlaylistMetadataObservation.sameCatalogMetadata([cold], [hydrated]))
    }

    @Test("ArtworkCacheKey.data is deterministic and distinguishes mutated buffers", arguments: [42, 1337, 9001])
    func artworkDataCacheKeyDeterminismAndSensitivity(seed: UInt64) {
        var rng = SeededGenerator(seed: seed)
        let size = 4096
        var bytes = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            bytes[index] = UInt8.random(in: 0...255, using: &rng)
        }
        let base = Data(bytes)
        let baseKey = ArtworkCacheKey.data(base)
        #expect(baseKey == ArtworkCacheKey.data(Data(bytes)))

        // Mutating head, middle, tail, or length must produce distinct keys.
        var headMut = bytes
        headMut[3] &+= 1
        #expect(ArtworkCacheKey.data(Data(headMut)) != baseKey)

        var midMut = bytes
        midMut[size / 2] &+= 1
        #expect(ArtworkCacheKey.data(Data(midMut)) != baseKey)

        var tailMut = bytes
        tailMut[size - 2] &+= 1
        #expect(ArtworkCacheKey.data(Data(tailMut)) != baseKey)

        var shorter = bytes
        shorter.removeLast()
        #expect(ArtworkCacheKey.data(Data(shorter)) != baseKey)
    }

    @Test("PlaybackRowObservation matches by trackId or URL path")
    @MainActor
    func playbackRowObservationMatching() {
        let obs = PlaybackRowObservation()
        let first = Self.makeTrack(id: 101, title: "First")
        let second = Self.makeTrack(id: 202, title: "Second")
        var noID = Track(url: URL(fileURLWithPath: "/music/loose.mp3"))
        noID.title = "Loose"

        #expect(!obs.isCurrent(first))
        #expect(!obs.isPlaying)

        obs.update(track: first)
        obs.update(isPlaying: true)
        #expect(obs.isCurrent(first))
        #expect(!obs.isCurrent(second))
        #expect(obs.isPlaying)

        obs.update(track: noID)
        obs.update(isPlaying: false)
        #expect(obs.isCurrent(noID))
        #expect(!obs.isCurrent(first))
        #expect(!obs.isPlaying)

        obs.update(track: nil)
        #expect(!obs.isCurrent(noID))
    }

    @Test("SinglePlaylistObservation propagates relocated URL and metadata updates")
    func singlePlaylistDetectsTrackContentChanges() {
        let track = Self.makeTrack(id: 7, title: "Original")
        let base = Playlist(name: "Smart", tracks: [track])

        var relocatedTrack = Track(url: URL(fileURLWithPath: "/moved/\(track.title).mp3"))
        relocatedTrack.trackId = track.trackId
        relocatedTrack.title = track.title
        relocatedTrack.artist = track.artist
        relocatedTrack.album = track.album
        relocatedTrack.duration = track.duration
        var relocated = base
        relocated.tracks = [relocatedTrack]
        #expect(!SinglePlaylistObservation.samePlaylist(base, relocated))

        var retitledTrack = track
        retitledTrack.title = "Renamed"
        var retitled = base
        retitled.tracks = [retitledTrack]
        #expect(!SinglePlaylistObservation.samePlaylist(base, retitled))

        #expect(SinglePlaylistObservation.samePlaylist(base, base))
    }
}
