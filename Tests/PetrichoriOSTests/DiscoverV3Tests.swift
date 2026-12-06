import Foundation
import GRDB
import Testing
@testable import Petrichor

@Suite(.serialized)
struct DiscoverV3Tests {
    // MARK: - Pure V3 Selector Properties

    @Test func v3MixesUnplayedAndForgottenAndInterleavesThem() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldPlay = now.addingTimeInterval(-60 * 86_400)

        var candidates: [DiscoverCandidate] = []
        for idx in 1...80 {
            candidates.append(
                DiscoverCandidate(
                    trackId: Int64(idx),
                    primaryArtistKey: "unplayedartist\(idx)",
                    albumKey: "ualbum\(idx)",
                    folderKey: idx.isMultiple(of: 2) ? "VK" : "Spotify",
                    playCount: 0,
                    isFavorite: false,
                    isDuplicate: false,
                    lastPlayedDate: nil,
                    discoverHeardAt: nil,
                    discoverLastShownAt: nil
                )
            )
        }
        for idx in 81...110 {
            candidates.append(
                DiscoverCandidate(
                    trackId: Int64(idx),
                    primaryArtistKey: "forgottenartist\(idx)",
                    albumKey: "falbum\(idx)",
                    folderKey: "Yandex",
                    playCount: 1,
                    isFavorite: false,
                    isDuplicate: false,
                    lastPlayedDate: oldPlay,
                    discoverHeardAt: nil,
                    discoverLastShownAt: nil
                )
            )
        }

        let picked = DiscoverSelector.select(from: candidates, limit: 50, now: now, seed: 42)
        #expect(picked.count == 50)
        #expect(Set(picked).count == 50)

        let forgottenIds = Set(Int64(81)...Int64(110))
        let forgottenCount = picked.filter { forgottenIds.contains($0) }.count
        #expect(forgottenCount == 10)
        // Forgotten picks are interleaved, not dumped into the last 10 slots.
        let firstHalfForgotten = picked.prefix(25).filter { forgottenIds.contains($0) }.count
        #expect(firstHalfForgotten >= 3)
    }

    @Test(arguments: [7, 19, 31, 53, 89])
    func v3EnforcesArtistCapAndZeroRepeatsWithinCooldown(seed: UInt64) {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        var candidates: [DiscoverCandidate] = []
        var nextId: Int64 = 1

        // Three heavy artists with 30 tracks each (mirrors skewed real library).
        for artistIdx in 1...3 {
            for songIdx in 1...30 {
                candidates.append(
                    DiscoverCandidate(
                        trackId: nextId,
                        primaryArtistKey: "heavy\(artistIdx)",
                        albumKey: "heavyalb\(artistIdx)_\(songIdx)",
                        folderKey: "HeavyFolder",
                        playCount: 0,
                        isFavorite: false,
                        isDuplicate: false,
                        lastPlayedDate: nil,
                        discoverHeardAt: nil,
                        discoverLastShownAt: nil
                    )
                )
                nextId += 1
            }
        }
        // 240 single-track artists.
        for idx in 1...240 {
            candidates.append(
                DiscoverCandidate(
                    trackId: nextId,
                    primaryArtistKey: "indie\(idx)",
                    albumKey: "indiealb\(idx)",
                    folderKey: idx.isMultiple(of: 2) ? "Spotify" : "Yandex",
                    playCount: 0,
                    isFavorite: false,
                    isDuplicate: false,
                    lastPlayedDate: nil,
                    discoverHeardAt: nil,
                    discoverLastShownAt: nil
                )
            )
            nextId += 1
        }

        let artistById = Dictionary(uniqueKeysWithValues: candidates.map { ($0.trackId, $0.primaryArtistKey) })
        var seenInWindow: Set<Int64> = []

        for day in 0..<6 {
            let now = baseNow.addingTimeInterval(Double(day) * 86_400)
            let draw = DiscoverSelector.select(
                from: candidates,
                limit: 30,
                now: now,
                seed: seed &+ UInt64(day)
            )
            #expect(draw.count == 30)

            let uniqueArtists = Set(draw.compactMap { artistById[$0] })
            #expect(uniqueArtists.count == 30)
            #expect(seenInWindow.isDisjoint(with: draw))
            seenInWindow.formUnion(draw)

            // Stamp shown timestamp (as DB + PlaybackJournal does across devices).
            let drawnSet = Set(draw)
            candidates = candidates.map { item in
                guard drawnSet.contains(item.trackId) else { return item }
                return DiscoverCandidate(
                    trackId: item.trackId,
                    primaryArtistKey: item.primaryArtistKey,
                    albumKey: item.albumKey,
                    folderKey: item.folderKey,
                    playCount: item.playCount,
                    isFavorite: item.isFavorite,
                    isDuplicate: item.isDuplicate,
                    lastPlayedDate: item.lastPlayedDate,
                    discoverHeardAt: item.discoverHeardAt,
                    discoverLastShownAt: now
                )
            }
        }
    }

    @Test func primaryArtistKeyNormalizesUnicodeAndSplitsCollaborators() {
        let nfc = DiscoverSelector.primaryArtistKey(from: "Алла Пугачёва, Guest")
        let nfd = DiscoverSelector.primaryArtistKey(from: "алла пугачева feat. Другой".decomposedStringWithCanonicalMapping)
        #expect(nfc == nfd)
        #expect(nfc == "аллапугачева")
    }

    // MARK: - Cross-Device PlaybackJournal Exposure Sync + Active-Draw Eviction

    @Test func playbackJournalSyncsDiscoverHeardAndShownToSQLiteIdempotently() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let trackPath = "Моя музыка/Spotify/0082 - gotlibgotlibgotlib - track.mp3"
        let trackId: Int64 = try await manager.dbQueue.write { db in
            let track = try insertTestTrack(db, file: trackPath, title: "Track", artist: "Artist")
            return try #require(track.trackId)
        }

        let tShown = Date(timeIntervalSince1970: 1_800_000_100)
        let tHeard = Date(timeIntervalSince1970: 1_800_000_200)
        let shownEvent = PlaybackJournalEvent.discoverShown(path: trackPath, at: tShown)
        let heardEvent = PlaybackJournalEvent.discoverHeard(path: trackPath, at: tHeard)

        let shownLine = try PlaybackJournalCodec.encodeLine(shownEvent)
        let heardLine = try PlaybackJournalCodec.encodeLine(heardEvent)
        #expect(try PlaybackJournalCodec.decodeLine(shownLine) == shownEvent)
        #expect(try PlaybackJournalCodec.decodeLine(heardLine) == heardEvent)

        let peerFile = directory.appendingPathComponent("peer-journal.jsonl")
        try (shownLine + "\n" + heardLine + "\n").write(to: peerFile, atomically: true, encoding: .utf8)

        let first = try PlaybackJournalApplier.apply(fileURL: peerFile, databaseManager: manager)
        #expect(first.applied == 2)
        let second = try PlaybackJournalApplier.apply(fileURL: peerFile, databaseManager: manager)
        #expect(second.applied == 0)

        let exposure: (Date?, Date?) = try await manager.dbQueue.read { db in
            let row = try Row.fetchOne(
                db,
                sql: "SELECT last_shown_at, heard_at FROM discover_exposure WHERE track_id = ?",
                arguments: [trackId]
            )
            return (row?["last_shown_at"] as Date?, row?["heard_at"] as Date?)
        }
        #expect(exposure.0 == tShown)
        #expect(exposure.1 == tHeard)
    }

    @Test func activeDiscoverRotationEvictsPeerHeardAndFavoritedTracksWhileKeepingOrder() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        let drawnAt = Date(timeIntervalSince1970: 1_800_000_000)
        let afterDraw = drawnAt.addingTimeInterval(600)

        let ids: [Int64] = try await manager.dbQueue.write { db in
            var created: [Int64] = []
            for idx in 1...4 {
                let track = try insertTestTrack(db, file: "t\(idx).mp3", title: "T\(idx)", artist: "A\(idx)")
                created.append(try #require(track.trackId))
            }
            // Track 2 was favorited after draw.
            try db.execute(sql: "UPDATE tracks SET is_favorite = 1 WHERE id = ?", arguments: [created[1]])
            return created
        }

        // Track 3 was heard (skipped) after draw.
        manager.recordDiscoverHeard(trackId: ids[2], at: afterDraw)

        // Reverse order on purpose to confirm draw order is preserved, not SQLite id order.
        let savedOrder = [ids[3], ids[2], ids[1], ids[0]]
        let active = manager.getActiveDiscoverTracks(byIds: savedOrder, drawnAt: drawnAt, populateArtwork: false)
        #expect(active.compactMap(\.trackId) == [ids[3], ids[0]])
    }

    @Test func fallbackPoolStillExcludesHeardTracks() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let heard = DiscoverCandidate(
            trackId: 1,
            primaryArtistKey: "solo artist",
            albumKey: "album-10",
            folderKey: "VK",
            playCount: 0,
            isFavorite: false,
            isDuplicate: false,
            lastPlayedDate: nil,
            discoverHeardAt: now.addingTimeInterval(-3600),
            discoverLastShownAt: nil
        )

        let picked = DiscoverSelector.select(from: [heard], limit: 50, now: now, seed: 42)
        #expect(picked.isEmpty)
    }
}
