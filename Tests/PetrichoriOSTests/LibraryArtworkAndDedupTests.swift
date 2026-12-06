import Foundation
import GRDB
import Testing
@testable import Petrichor

@Suite(.serialized)
struct LibraryArtworkAndDedupTests {
    // MARK: - Thumbnail Fallback for Track-Level Artwork (249 Unknown Album tracks)

    @Test func populateThumbnailsFallsBackToTrackArtworkWhenAlbumMissing() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let cover = makeTestImage(width: 240, height: 240)
        try await manager.dbQueue.write { db in
            var track = try insertTestTrack(db, file: "single.mp3", title: "Loose Single", artist: "Artist")
            track.trackArtworkData = cover
            try track.update(db)
        }

        var unlimited = try await manager.dbQueue.read { try Track.fetchAll($0) }
        manager.populateAlbumArtworkThumbnailsForTracks(&unlimited)
        #expect(unlimited.first?.albumArtworkThumbnail == cover)

        var limited = try await manager.dbQueue.read { try Track.fetchAll($0) }
        manager.populateAlbumArtworkThumbnailsForTracks(&limited, limit: 4)
        #expect(limited.first?.albumArtworkThumbnail == cover)
    }

    @Test func populateThumbnailsLimitCountsAlbumAndTrackFallbacksTogether() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let albumCover = makeTestImage(width: 240, height: 240)
        let trackCover = makeTestImage(width: 200, height: 200)
        try await manager.dbQueue.write { db in
            for idx in 1...2 {
                var track = try insertTestTrack(db, file: "a\(idx).mp3", title: "Album \(idx)", artist: "Band", album: "LP \(idx)")
                try manager.processTrackAlbum(&track, in: db)
                try track.update(db)
                if let albumId = track.albumId {
                    try manager.updateAlbumArtwork(albumId, artworkData: albumCover, in: db)
                }
            }
            for idx in 1...4 {
                var track = try insertTestTrack(db, file: "u\(idx).mp3", title: "Loose \(idx)", artist: "Solo")
                track.trackArtworkData = trackCover
                try track.update(db)
            }
        }

        var tracks = try await manager.dbQueue.read { try Track.order(Track.Columns.trackId.asc).fetchAll($0) }
        manager.populateAlbumArtworkThumbnailsForTracks(&tracks, limit: 4)
        let filledCount = tracks.filter { $0.albumArtworkThumbnail != nil }.count
        #expect(filledCount == 4)
    }

    // MARK: - Incremental Rescan Repairs Missing Album Artwork (156 tracks with APIC on disk)

    @Test func incrementalScanRepairsAlbumWithMissingArtworkEvenWhenFileMtimeUnchanged() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-art-repair-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fileURL = root.appendingPathComponent("berry.mp3")
        try Data([0xFF, 0xFB, 0x90, 0x00]).write(to: fileURL)

        let cover = makeTestImage(width: 600, height: 600)
        MetadataEngine.readerOverride = TestMetadataReader.shared
        defer { MetadataEngine.readerOverride = nil }
        TestMetadataReader.shared.setOverride(
            for: fileURL,
            artist: "Kendrick Lamar",
            title: "The Blacker the Berry",
            album: "To Pimp A Butterfly",
            artworkData: cover
        )

        let manager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
        _ = try await manager.addFoldersAsync([root], bookmarkDataMap: [:])

        // Simulate the 2026-12-01 migration state: album row exists with NULL artwork while file mtime matches DB.
        try await manager.dbQueue.write { db in
            try db.execute(sql: "UPDATE albums SET artwork_data = NULL, artwork_thumbnail = NULL")
        }
        let clearedHasArt = try await manager.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM albums WHERE artwork_data IS NOT NULL")
        }
        #expect(clearedHasArt == 0)

        let folders = try await manager.dbQueue.read { try Folder.fetchAll($0) }
        try await manager.scanFoldersForTracks(folders, showActivityInTray: false)

        let repairedHasArt = try await manager.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM albums WHERE artwork_data IS NOT NULL AND artwork_thumbnail IS NOT NULL")
        }
        #expect(repairedHasArt == 1)
    }

    // MARK: - Canonical Duplicate Detection (NFC, Cyrillic, Album/Year, Duration Boundary, Variants)

    @Test func duplicateDetectionMatchesAcrossAlbumYearUnicodeAndRoundingBoundary() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let nfcTitle = "ДУРАЧЬЁ".precomposedStringWithCanonicalMapping
        let nfdTitle = "дурачьё".decomposedStringWithCanonicalMapping

        try await manager.dbQueue.write { db in
            var first = try insertTestTrack(db, file: "1.mp3", title: nfcTitle, artist: "104, Truwer", album: "ДУРАЧЬЁ")
            first.duration = 240.9
            first.bitrate = 320
            first.year = "2020"
            try first.update(db)

            var second = try insertTestTrack(db, file: "2.mp3", title: nfdTitle, artist: "Truwer; 104", album: "Single")
            second.duration = 241.1
            second.bitrate = 256
            second.year = ""
            try second.update(db)
        }

        await manager.detectAndMarkDuplicates()

        let tracks = try await manager.dbQueue.read { try Track.order(Track.Columns.trackId.asc).fetchAll($0) }
        #expect(tracks.count == 2)
        #expect(tracks[0].isDuplicate == false)
        #expect(tracks[1].isDuplicate == true)
    }

    @Test func duplicateDetectionKeepsDistinctTaggedVersionsSeparate() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await manager.dbQueue.write { db in
            var original = try insertTestTrack(db, file: "orig.mp3", title: "PRIDE.", artist: "Kendrick Lamar", album: "DAMN.")
            original.duration = 275.0
            original.bitrate = 320
            try original.update(db)

            var instrumental = try insertTestTrack(db, file: "inst.mp3", title: "PRIDE. (Instrumental)", artist: "Kendrick Lamar", album: "DAMN.")
            instrumental.duration = 275.0
            instrumental.bitrate = 320
            try instrumental.update(db)

            var remix = try insertTestTrack(db, file: "rmx.mp3", title: "PRIDE. (Soulwax Remix)", artist: "Kendrick Lamar", album: "DAMN.")
            remix.duration = 275.0
            remix.bitrate = 320
            try remix.update(db)
        }

        await manager.detectAndMarkDuplicates()

        let dupCount = try await manager.dbQueue.read { try Track.filter(Track.Columns.isDuplicate == true).fetchCount($0) }
        #expect(dupCount == 0)
    }

    private struct TrackSpec {
        let file: String
        let title: String
        let artist: String
        let album: String
        let dur: Double
        let br: Int
    }

    @Test(arguments: [11, 29, 47, 73, 101])
    func duplicateDetectionIsOrderIndependentAndIdempotent(seed: UInt64) async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        var specs: [TrackSpec] = [
            TrackSpec(file: "a1.mp3", title: "Pursuit", artist: "Gesaffelstein", album: "Aleph", dur: 247.7, br: 320),
            TrackSpec(file: "a2.mp3", title: "pursuit", artist: "Gesaffelstein", album: "Unknown Album", dur: 247.6, br: 256),
            TrackSpec(file: "b1.mp3", title: "Стресс", artist: "SALUKI", album: "Стресс", dur: 138.3, br: 320),
            TrackSpec(file: "b2.mp3", title: "СТРЕСС", artist: "Saluki", album: "Топ 2020", dur: 134.8, br: 253),
            TrackSpec(file: "c1.mp3", title: "Boredom", artist: "Tyler, The Creator", album: "Flower Boy", dur: 320.0, br: 320),
            TrackSpec(file: "c2.mp3", title: "Boredom (Instrumental)", artist: "Tyler, The Creator", album: "Flower Boy", dur: 320.0, br: 320)
        ]

        // Deterministic Fisher-Yates shuffle with fixed seed
        var state = seed
        for i in stride(from: specs.count - 1, through: 1, by: -1) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let j = Int(state % UInt64(i + 1))
            specs.swapAt(i, j)
        }

        let shuffledSpecs = specs
        try await manager.dbQueue.write { db in
            for spec in shuffledSpecs {
                var track = try insertTestTrack(db, file: spec.file, title: spec.title, artist: spec.artist, album: spec.album)
                track.duration = spec.dur
                track.bitrate = spec.br
                try track.update(db)
            }
        }

        await manager.detectAndMarkDuplicates()
        let firstPass = try await manager.dbQueue.read {
            try Track.fetchAll($0).reduce(into: [String: Bool]()) { $0[$1.url.lastPathComponent] = $1.isDuplicate }
        }
        await manager.detectAndMarkDuplicates()
        let secondPass = try await manager.dbQueue.read {
            try Track.fetchAll($0).reduce(into: [String: Bool]()) { $0[$1.url.lastPathComponent] = $1.isDuplicate }
        }

        #expect(firstPass == secondPass)
        #expect(firstPass["a1.mp3"] == false)
        #expect(firstPass["a2.mp3"] == true)
        #expect(firstPass["b1.mp3"] == false)
        #expect(firstPass["b2.mp3"] == true)
        #expect(firstPass["c1.mp3"] == false)
        #expect(firstPass["c2.mp3"] == false)
    }

    @Test func unparenthesizedFeatPreservesTrailingVersionQualifier() {
        let studio = TrackDeduplication.canonicalKey(title: "Song feat. Guest", artist: "Artist")
        let live = TrackDeduplication.canonicalKey(title: "Song feat. Guest (Live)", artist: "Artist")
        let remix = TrackDeduplication.canonicalKey(title: "Song feat. Guest (Remix)", artist: "Artist")

        #expect(studio != live)
        #expect(studio != remix)
        #expect(live != remix)
    }

    @Test func updateAlbumArtworkRegeneratesMissingThumbnailEvenWhenBytesMatch() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let jpeg = makeTestImage(width: 240, height: 240)
        let albumId: Int64 = try await manager.dbQueue.write { db in
            let album = Album(title: "Thumb Test")
            album.artworkData = jpeg
            album.artworkThumbnail = nil
            try album.insert(db)
            let id = try #require(album.id)
            try manager.updateAlbumArtwork(id, artworkData: jpeg, replacingExisting: true, in: db)
            return id
        }

        let repaired = try await manager.dbQueue.read { try Album.fetchOne($0, key: albumId) }
        #expect(repaired?.artworkData == jpeg)
        #expect(repaired?.artworkThumbnail != nil)
    }
}
