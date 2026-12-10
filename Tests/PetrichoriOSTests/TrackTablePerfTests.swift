#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import GRDB
import os
import SwiftUI
import Testing
@testable import Petrichor

private enum TrackTablePerfTestError: Error {
    case imageEncodingFailed
    case missingRowID
}

@Suite("macOS TrackTable & TrackArtworkCache Performance")
struct TrackTablePerfTests {
    private static func makeJPEG(width: Int, height: Int, seed: Int) throws -> Data {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw TrackTablePerfTestError.imageEncodingFailed }

        let red = CGFloat((seed * 53) % 255) / 255.0
        let green = CGFloat((seed * 97) % 255) / 255.0
        let blue = CGFloat((seed * 193) % 255) / 255.0
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for stripe in 0..<24 {
            let shade = CGFloat((seed + stripe * 17) % 255) / 255.0
            ctx.setFillColor(CGColor(red: shade, green: 1 - shade, blue: red, alpha: 0.6))
            ctx.fill(CGRect(x: stripe * (width / 24), y: (stripe * 29) % height, width: width / 32, height: height / 6))
        }
        guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.85) else {
            throw TrackTablePerfTestError.imageEncodingFailed
        }
        return data
    }

    private static func elapsedMs(_ start: ContinuousClock.Instant) -> Double {
        let dur = ContinuousClock.now - start
        return Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1e15
    }

    private static func seedDatabase(
        _ dbManager: DatabaseManager,
        albumCount: Int,
        tracksPerAlbum: Int
    ) throws -> [Track] {
        let thumbJPEG = try makeJPEG(width: 420, height: 420, seed: 7)
        let fullJPEGs = try (0..<albumCount).map { try makeJPEG(width: 960, height: 960, seed: $0 + 100) }
        return try dbManager.dbQueue.write { db in
            let folder = Folder(url: LibraryPathStore.libraryRoot)
            try folder.insert(db)
            guard let folderId = try Int64.fetchOne(db, sql: "SELECT id FROM folders ORDER BY id LIMIT 1") else {
                throw TrackTablePerfTestError.missingRowID
            }
            let albumIDs = try insertAlbums(db, count: albumCount, thumb: thumbJPEG, fullJPEGs: fullJPEGs)
            try insertTracks(db, folderId: folderId, albumIDs: albumIDs, tracksPerAlbum: tracksPerAlbum)
            return try Track.lightweightRequest().fetchAll(db)
        }
    }

    private static func insertAlbums(
        _ db: Database,
        count: Int,
        thumb: Data,
        fullJPEGs: [Data]
    ) throws -> [Int64] {
        var ids: [Int64] = []
        for index in 0..<count {
            let album = Album(title: "Album \(index)")
            album.artworkThumbnail = thumb
            album.artworkData = fullJPEGs[index]
            try album.insert(db)
            guard let albumId = album.id else { throw TrackTablePerfTestError.missingRowID }
            ids.append(albumId)
        }
        return ids
    }

    private static func insertTracks(
        _ db: Database,
        folderId: Int64,
        albumIDs: [Int64],
        tracksPerAlbum: Int
    ) throws {
        let now = Date()
        for idx in 0..<(albumIDs.count * tracksPerAlbum) {
            let albumIndex = idx / tracksPerAlbum
            var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Music/\(albumIndex)/\(idx).mp3"))
            track.folderId = folderId
            track.title = "Song \(idx)"
            track.artist = "Artist \(albumIndex)"
            track.album = "Album \(albumIndex)"
            track.genre = "Electronic"
            track.year = "2024"
            track.duration = 210
            track.trackNumber = (idx % tracksPerAlbum) + 1
            track.discNumber = 1
            track.albumId = albumIDs[albumIndex]
            track.isFavorite = idx.isMultiple(of: 5)
            track.dateAdded = now.addingTimeInterval(-Double(idx * 60))
            try track.insert(db)
        }
    }

    private static func makeTempDatabase() throws -> (root: URL, dbManager: DatabaseManager) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-table-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, try DatabaseManager(pool: makeTestDatabasePool(in: root)))
    }

    @Test func albumKeyedCacheReadsOncePerAlbum() async throws {
        let (root, dbManager) = try Self.makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }
        let tracks = try Self.seedDatabase(dbManager, albumCount: 10, tracksPerAlbum: 15)

        let cache = TrackArtworkCache()
        let dbReads = OSAllocatedUnfairLock(initialState: 0)
        let bytesRead = OSAllocatedUnfairLock(initialState: 0)
        var syncHits = 0

        for track in tracks {
            if cache.getCachedImage(for: track) != nil {
                syncHits += 1
                continue
            }
            let image = await cache.loadImage(for: track) {
                let data = TrackArtworkCache.loadListArtworkData(for: track, database: dbManager)
                dbReads.withLock { $0 += 1 }
                bytesRead.withLock { $0 += data?.count ?? 0 }
                return data
            }
            #expect(image != nil)
        }
        #expect(dbReads.withLock { $0 } == 10)
        #expect(syncHits == 140)
        #expect(bytesRead.withLock { $0 } < 500_000)
    }

    @Test func concurrentBurstCoalescesToSingleRead() async throws {
        let (root, dbManager) = try Self.makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }
        let tracks = try Self.seedDatabase(dbManager, albumCount: 2, tracksPerAlbum: 15)

        let cache = TrackArtworkCache()
        let burstReads = OSAllocatedUnfairLock(initialState: 0)
        let loadedCount = await withTaskGroup(of: Bool.self) { group in
            for track in tracks.prefix(15) {
                group.addTask {
                    let img = await cache.loadImage(for: track) {
                        burstReads.withLock { $0 += 1 }
                        return TrackArtworkCache.loadListArtworkData(for: track, database: dbManager)
                    }
                    return img != nil
                }
            }
            var count = 0
            for await ok in group where ok { count += 1 }
            return count
        }
        #expect(loadedCount == 15)
        #expect(burstReads.withLock { $0 } == 1)
    }

    @MainActor
    private static func makeTrackTableFixture(
        tracks: [Track],
        dbManager: DatabaseManager,
        listID: UUID,
        currentTrack: Track?,
        isPlaying: Bool,
        favoritesRevision: Int
    ) -> TrackTable {
        TrackTable(
            listID: listID,
            tracks: tracks,
            selection: .constant([]),
            sortOrder: .constant([KeyPathComparator(\Track.title, order: .forward)]),
            isCustomSort: false,
            layout: .standard,
            rowSize: .expanded,
            showsTrackNumbers: true,
            database: dbManager,
            currentTrack: currentTrack,
            isPlaying: isPlaying,
            favoritesRevision: favoritesRevision,
            isFavorite: { $0.isFavorite },
            onPlayTrack: { _ in },
            onTogglePlayPause: {},
            onPrimaryAction: { _ in },
            onToggleFavorite: { _, _ in },
            contextMenuItems: { _ in [] }
        )
    }

    @MainActor
    private static func makeConfiguredScrollView(
        coordinator: TrackTable.Coordinator
    ) -> (TrackScrollView, TrackNSTableView) {
        let table = TrackNSTableView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
        let visibleIDs: Set<String> = [
            "favorite", "title", "artist", "album", "genre", "year", "dateAdded", "duration", "more"
        ]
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
        let scrollView = TrackScrollView(header: nil, table: table)
        scrollView.frame = NSRect(x: 0, y: 0, width: 1100, height: 800)
        scrollView.layoutSubtreeIfNeeded()
        return (scrollView, table)
    }

    @MainActor
    @Test func trackTableIncrementalReloadAndScroll() throws {
        let (root, dbManager) = try Self.makeTempDatabase()
        defer { try? FileManager.default.removeItem(at: root) }
        var tracks = try Self.seedDatabase(dbManager, albumCount: 40, tracksPerAlbum: 15)
        dbManager.populateAlbumArtworkThumbnailsForTracks(&tracks)

        let listID = UUID()
        let make = { (current: Track?, playing: Bool, rev: Int) in
            Self.makeTrackTableFixture(
                tracks: tracks,
                dbManager: dbManager,
                listID: listID,
                currentTrack: current,
                isPlaying: playing,
                favoritesRevision: rev
            )
        }
        let initial = make(tracks.first, true, 0)
        let coordinator = initial.makeCoordinator()
        let (scrollView, table) = Self.makeConfiguredScrollView(coordinator: coordinator)
        for step in 0..<40 {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * table.rowHeight * 5))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            table.layoutSubtreeIfNeeded()
        }

        let updateStart = ContinuousClock.now
        for _ in 0..<60 { coordinator.update(with: initial) }
        #expect(Self.elapsedMs(updateStart) < 200)

        coordinator.update(with: make(tracks[1], false, 1))
        #expect(coordinator.parent.currentTrack?.id == tracks[1].id)
        #expect(!coordinator.parent.isPlaying)
    }
}
#endif
