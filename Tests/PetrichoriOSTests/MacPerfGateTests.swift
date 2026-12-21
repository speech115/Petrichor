#if os(macOS)
import AppKit
import CoreGraphics
import Darwin
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import Petrichor

private enum MacPerfGateEnv {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["PETRICHOR_MAC_PERF"] == "1"
    }
}

private enum MacPerfGateError: Error {
    case imageEncodingFailed
    case missingRowID
}

private final class GateTrackTableView: NSTableView {
    var fullReloadCount = 0
    var incrementalReloadCount = 0

    func resetCounters() {
        fullReloadCount = 0
        incrementalReloadCount = 0
    }

    override func reloadData() {
        fullReloadCount += 1
        super.reloadData()
    }

    override func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
        incrementalReloadCount += 1
        super.reloadData(forRowIndexes: rowIndexes, columnIndexes: columnIndexes)
    }
}

private struct GateFixture {
    let root: URL
    let dbURL: URL
    let database: DatabaseManager
    let playlistID: UUID
    let tracks: [Track]
}

@Suite("macOS Performance Gate", .serialized)
struct MacPerfGateTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    @Test func macPerfGateSanityChecks() throws {
        let fixture = try makeGateFixture(trackCount: 60, albumCount: 5, now: Self.now)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        #expect(fixture.database.loadTracksForPlaylist(fixture.playlistID, populateArtwork: false).count == 60)
        #expect(!fixture.database.searchTracksUsingFTS("Song", populateArtwork: false).isEmpty)

        let table = makeGateTrackTable(fixture: fixture, currentTrack: fixture.tracks.first, isPlaying: true)
        let coordinator = table.makeCoordinator()
        let (_, nsTable) = makeGateScrollView(coordinator: coordinator)
        coordinator.update(with: table)
        nsTable.layoutSubtreeIfNeeded()
        nsTable.resetCounters()
        coordinator.update(with: table)
        #expect(nsTable.fullReloadCount == 0 && nsTable.incrementalReloadCount == 0)

        let encoded = try JSONEncoder().encode(makeGatePlaybackState(fixture: fixture))
        let decoded = try JSONDecoder().decode(PlaybackState.self, from: encoded)
        #expect(decoded.queueTrackIds.count == 60 && currentPhysFootprintMB() > 0)
    }

    @MainActor
    @Test(.enabled(if: MacPerfGateEnv.isEnabled)) func dbPlaylistLoadAndSearchGate() throws {
        let fixture = try makeGateFixture(trackCount: 2200, albumCount: 150, now: Self.now)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let library = LibraryManager(databaseManager: fixture.database, deferLaunchWork: true)

        let loadMedianMs = medianGateMs(runs: 5) {
            var tracks = fixture.database.loadTracksForPlaylist(fixture.playlistID, populateArtwork: false)
            fixture.database.populateAlbumArtworkThumbnailsForTracks(&tracks)
            #expect(tracks.count == 2200)
        }
        let homeMedianMs = medianGateMs(runs: 5) {
            let feed = library.homeFeedAlbumsAndArtists(excludingFromHeavy: [], trackCountsByAlbumID: [:], now: Self.now)
            #expect(!feed.recentlyAdded.isEmpty)
        }
        let searchMedianMs = medianGateMs(runs: 5) {
            #expect(!fixture.database.searchTracksUsingFTS("Song", populateArtwork: false).isEmpty)
        }

        emitGateMetric("db_playlist_load_ms", value: loadMedianMs, budget: 250.0, unit: "ms")
        emitGateMetric("db_home_feed_ms", value: homeMedianMs, budget: 300.0, unit: "ms")
        emitGateMetric("db_fts_search_ms", value: searchMedianMs, budget: 100.0, unit: "ms")
        #expect(loadMedianMs < 250.0 && homeMedianMs < 300.0 && searchMedianMs < 100.0)
    }

    @MainActor
    @Test(.enabled(if: MacPerfGateEnv.isEnabled)) func trackTableUpdateAndScrollGate() throws {
        let fixture = try makeGateFixture(trackCount: 2200, albumCount: 150, now: Self.now)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let initial = makeGateTrackTable(fixture: fixture, currentTrack: fixture.tracks[0], isPlaying: true)
        let coordinator = initial.makeCoordinator()
        let (scrollView, table) = makeGateScrollView(coordinator: coordinator)
        coordinator.update(with: initial)
        table.layoutSubtreeIfNeeded()
        table.resetCounters()

        let unchangedMs = measureGateMs { for _ in 0..<60 { coordinator.update(with: initial) } }
        #expect(table.fullReloadCount == 0 && table.incrementalReloadCount == 0)

        let playbackSwitchMs = measureGatePlaybackSwitches(fixture: fixture, coordinator: coordinator, table: table)
        let scrollSweepMs = measureGateMs {
            for row in stride(from: 0, to: fixture.tracks.count, by: 200) {
                table.scrollRowToVisible(row)
                scrollView.layoutSubtreeIfNeeded()
            }
        }
        _ = scrollView
        emitGateMetric("tracktable_60_noop_updates_ms", value: unchangedMs, budget: 200.0, unit: "ms")
        emitGateMetric("tracktable_20_playback_switches_ms", value: playbackSwitchMs, budget: 250.0, unit: "ms")
        emitGateMetric("tracktable_scroll_sweep_ms", value: scrollSweepMs, budget: 600.0, unit: "ms")
        #expect(table.fullReloadCount == 0 && unchangedMs < 200.0 && playbackSwitchMs < 250.0 && scrollSweepMs < 600.0)
    }

    @MainActor
    @Test(.enabled(if: MacPerfGateEnv.isEnabled)) func coldRestoreAndQueuePayloadGate() throws {
        let fixture = try makeGateFixture(trackCount: 2200, albumCount: 150, now: Self.now)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let state = makeGatePlaybackState(fixture: fixture)
        var encodedBytes = 0
        let roundTripMs = medianGateMs(runs: 5) {
            let data = (try? JSONEncoder().encode(state)) ?? Data()
            encodedBytes = data.count
            _ = try? JSONDecoder().decode(PlaybackState.self, from: data)
        }
        let coldRestoreMs = measureGateMs {
            if let pool = try? DatabasePool(path: fixture.dbURL.path), let reopened = try? DatabaseManager(pool: pool) {
                #expect(reopened.loadTracksForPlaylist(fixture.playlistID, populateArtwork: false).count == 2200)
            } else {
                Issue.record("Failed to reopen test DatabaseManager at \(fixture.dbURL.path)")
            }
        }

        emitGateMetric("playback_state_json_bytes", value: Double(encodedBytes), budget: 512_000.0, unit: "B")
        emitGateMetric("playback_state_roundtrip_ms", value: roundTripMs, budget: 100.0, unit: "ms")
        emitGateMetric("cold_db_restore_2200_ms", value: coldRestoreMs, budget: 250.0, unit: "ms")
        #expect(encodedBytes < 512_000 && roundTripMs < 100.0 && coldRestoreMs < 250.0)
    }

    @MainActor
    @Test(.enabled(if: MacPerfGateEnv.isEnabled)) func memoryFootprintGate() throws {
        let beforeMB = currentPhysFootprintMB()
        let fixture = try makeGateFixture(trackCount: 2200, albumCount: 150, now: Self.now)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let table = makeGateTrackTable(fixture: fixture, currentTrack: fixture.tracks.first, isPlaying: false)
        let coordinator = table.makeCoordinator()
        let (scrollView, nsTable) = makeGateScrollView(coordinator: coordinator)
        coordinator.update(with: table)
        nsTable.layoutSubtreeIfNeeded()
        _ = scrollView

        let afterMB = currentPhysFootprintMB()
        let deltaMB = max(0, afterMB - beforeMB)
        emitGateMetric("footprint_delta_2200_mb", value: deltaMB, budget: 150.0, unit: "MB")
        emitGateMetric("footprint_total_mb", value: afterMB, budget: 450.0, unit: "MB")
        #expect(deltaMB < 150.0 && afterMB < 450.0)
    }
}

// MARK: - Helpers

@MainActor
private func measureGatePlaybackSwitches(
    fixture: GateFixture,
    coordinator: TrackTable.Coordinator,
    table: GateTrackTableView
) -> Double {
    measureGateMs {
        for idx in 1...20 {
            let next = makeGateTrackTable(fixture: fixture, currentTrack: fixture.tracks[idx], isPlaying: true)
            coordinator.update(with: next)
            table.layoutSubtreeIfNeeded()
        }
    }
}

private func makeGateThumbJPEG() throws -> Data {
    let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: 120,
        height: 120,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo
    ) else { throw MacPerfGateError.imageEncodingFailed }
    ctx.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.75, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
    guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.85) else {
        throw MacPerfGateError.imageEncodingFailed
    }
    return data
}

private func makeGateFixture(trackCount: Int, albumCount: Int, now: Date) throws -> GateFixture {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-mac-gate-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let dbURL = root.appendingPathComponent("mac-perf-gate.db")
    let dbManager = try DatabaseManager(pool: DatabasePool(path: dbURL.path))
    let thumb = try makeGateThumbJPEG()
    let playlistID = try seedGateDatabase(dbManager, trackCount: trackCount, albumCount: albumCount, thumb: thumb, now: now)
    var tracks = dbManager.loadTracksForPlaylist(playlistID, populateArtwork: false)
    dbManager.populateAlbumArtworkThumbnailsForTracks(&tracks)
    return GateFixture(root: root, dbURL: dbURL, database: dbManager, playlistID: playlistID, tracks: tracks)
}

private func seedGateDatabase(_ dbManager: DatabaseManager, trackCount: Int, albumCount: Int, thumb: Data, now: Date) throws -> UUID {
    try dbManager.dbQueue.write { db in
        try Folder(url: LibraryPathStore.libraryRoot).insert(db)
        guard let folderId = try Int64.fetchOne(db, sql: "SELECT id FROM folders ORDER BY id LIMIT 1") else {
            throw MacPerfGateError.missingRowID
        }
        let albumIDs: [Int64] = try (0..<albumCount).compactMap { idx in
            let album = Album(title: "Gate Album \(idx)")
            album.artworkThumbnail = thumb
            try album.insert(db)
            return album.id
        }
        for trackIdx in 0..<trackCount {
            let albumIdx = trackIdx % max(albumCount, 1)
            let path = "Music/Gate Album \(albumIdx)/\(String(format: "%04d", trackIdx)).mp3"
            var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent(path))
            track.folderId = folderId
            track.title = "Gate Song \(trackIdx)"
            track.artist = "Gate Artist \(albumIdx)"
            track.album = "Gate Album \(albumIdx)"
            track.duration = 205
            track.albumId = albumIDs[albumIdx]
            track.lastPlayedDate = now.addingTimeInterval(TimeInterval(-trackIdx))
            track.playCount = trackIdx % 10
            try track.insert(db)
        }
        return try insertGatePlaylist(db: db, count: trackCount, now: now)
    }
}

private func insertGatePlaylist(db: Database, count: Int, now: Date) throws -> UUID {
    let playlist = Playlist(name: "Gate Playlist")
    try playlist.insert(db)
    let trackIDs: [Int64] = try Int64.fetchAll(db, sql: "SELECT id FROM tracks ORDER BY id LIMIT ?", arguments: [count])
    let rows = trackIDs.enumerated().map {
        let dateAdded = now.addingTimeInterval(TimeInterval($0.offset))
        return PlaylistTrack(playlistId: playlist.id.uuidString, trackId: $0.element, position: $0.offset, dateAdded: dateAdded)
    }
    try PlaylistTrack.insertMany(rows, db: db)
    return playlist.id
}

private func makeGatePlaybackState(fixture: GateFixture) -> PlaybackState {
    PlaybackState(
        currentTrack: fixture.tracks.first,
        playbackPosition: 42.0,
        queue: fixture.tracks,
        currentQueueIndex: 0,
        queueSource: .playlist,
        sourceIdentifier: fixture.playlistID.uuidString,
        volume: 0.75,
        isMuted: false,
        shuffleEnabled: false,
        repeatMode: .off
    )
}

@MainActor
private func makeGateTrackTable(fixture: GateFixture, currentTrack: Track?, isPlaying: Bool) -> TrackTable {
    TrackTable(
        listID: fixture.playlistID,
        tracks: fixture.tracks,
        selection: .constant([]),
        sortOrder: .constant([KeyPathComparator(\Track.title, order: .forward)]),
        isCustomSort: false,
        layout: .standard,
        rowSize: .expanded,
        showsTrackNumbers: true,
        database: fixture.database,
        currentTrack: currentTrack,
        isPlaying: isPlaying,
        favoritesRevision: 0,
        isFavorite: { $0.isFavorite },
        onPlayTrack: { _ in },
        onTogglePlayPause: {},
        onPrimaryAction: { _ in },
        onToggleFavorite: { _, _ in },
        contextMenuItems: { _ in [] }
    )
}

@MainActor
private func makeGateScrollView(coordinator: TrackTable.Coordinator) -> (NSScrollView, GateTrackTableView) {
    let table = GateTrackTableView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
    let visibleIDs: Set<String> = ["favorite", "title", "artist", "album", "genre", "year", "dateAdded", "duration", "more"]
    for col in TrackColumn.all {
        let tableCol = col.makeTableColumn(sortable: true)
        tableCol.isHidden = !visibleIDs.contains(col.id)
        table.addTableColumn(tableCol)
    }
    table.rowHeight = TableRowSize.expanded.rowHeight
    table.dataSource = coordinator
    table.delegate = coordinator
    coordinator.table = table
    coordinator.refreshColumnMetadata(in: table)
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
    scrollView.documentView = table
    scrollView.layoutSubtreeIfNeeded()
    return (scrollView, table)
}

private func measureGateMs(_ block: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    block()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
}

private func medianGateMs(runs: Int, _ block: () -> Void) -> Double {
    (0..<runs).map { _ in measureGateMs(block) }.sorted()[runs / 2]
}

private func currentPhysFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
}

private func emitGateMetric(_ name: String, value: Double, budget: Double, unit: String) {
    let formatted = String(format: "%.2f", value)
    let formattedBudget = String(format: "%.2f", budget)
    print("[MacPerfGate] metric=\(name) value=\(formatted) budget=\(formattedBudget) unit=\(unit)")
}
#endif
