#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import Petrichor

private enum TrackTablePerfTestError: Error {
    case imageEncodingFailed
    case missingRowID
}

private final class CountingTrackTableView: NSTableView {
    struct IncrementalReload {
        let rows: IndexSet
        let columns: IndexSet
    }

    var fullReloadCount = 0
    var incrementalReloads: [IncrementalReload] = []

    func resetCounters() {
        fullReloadCount = 0
        incrementalReloads.removeAll()
    }

    override func reloadData() {
        fullReloadCount += 1
        super.reloadData()
    }

    override func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
        incrementalReloads.append(IncrementalReload(rows: rowIndexes, columns: columnIndexes))
        super.reloadData(forRowIndexes: rowIndexes, columnIndexes: columnIndexes)
    }
}

@Suite("macOS TrackTable Incremental Reloads & Column Sync")
struct TrackTablePerfTests {
    private struct TableState {
        let currentTrack: Track?
        let isPlaying: Bool
        let favoritesRevision: Int
        let isFavorite: (Track) -> Bool
    }

    private static func makeThumbJPEG() throws -> Data {
        guard let ctx = CGContext(
            data: nil,
            width: 120,
            height: 120,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw TrackTablePerfTestError.imageEncodingFailed }

        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.85) else {
            throw TrackTablePerfTestError.imageEncodingFailed
        }
        return data
    }

    private static func makeFixtureDB(trackCount: Int) throws -> (URL, DatabaseManager, [Track]) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-table-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
        let thumb = try makeThumbJPEG()
        var tracks: [Track] = try dbManager.dbQueue.write { db in
            try Folder(url: LibraryPathStore.libraryRoot).insert(db)
            guard let folderId = try Int64.fetchOne(db, sql: "SELECT id FROM folders ORDER BY id LIMIT 1") else {
                throw TrackTablePerfTestError.missingRowID
            }
            let album = Album(title: "Album 0")
            album.artworkThumbnail = thumb
            try album.insert(db)
            guard let albumId = album.id else { throw TrackTablePerfTestError.missingRowID }
            for idx in 0..<trackCount {
                var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Music/\(idx).mp3"))
                track.folderId = folderId
                track.title = "Song \(idx)"
                track.artist = "Artist 0"
                track.album = "Album 0"
                track.duration = 210
                track.albumId = albumId
                track.isFavorite = idx == 0
                try track.insert(db)
            }
            return try Track.lightweightRequest().fetchAll(db)
        }
        dbManager.populateAlbumArtworkThumbnailsForTracks(&tracks)
        return (root, dbManager, tracks)
    }

    @MainActor
    private static func makeTrackTable(
        tracks: [Track],
        dbManager: DatabaseManager,
        listID: UUID,
        state: TableState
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
            currentTrack: state.currentTrack,
            isPlaying: state.isPlaying,
            favoritesRevision: state.favoritesRevision,
            isFavorite: state.isFavorite,
            onPlayTrack: { _ in },
            onTogglePlayPause: {},
            onPrimaryAction: { _ in },
            onToggleFavorite: { _, _ in },
            contextMenuItems: { _ in [] }
        )
    }

    @MainActor
    private static func makeScrollView(
        coordinator: TrackTable.Coordinator
    ) -> (NSScrollView, CountingTrackTableView) {
        let table = CountingTrackTableView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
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
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
        scrollView.documentView = table
        scrollView.layoutSubtreeIfNeeded()
        return (scrollView, table)
    }

    @MainActor
    private static func showsPlayingEqualizer(in table: NSTableView, titleColumn: Int, row: Int) -> Bool {
        guard let cell = table.view(atColumn: titleColumn, row: row, makeIfNecessary: false) as? TrackTitleCellView else {
            return false
        }
        return cell.subviews.contains { ($0 as? NowPlayingBarsView)?.isHidden == false }
    }

    @MainActor
    private static func showsFavoriteStar(in table: NSTableView, favoriteColumn: Int, row: Int) -> Bool {
        guard let cell = table.view(atColumn: favoriteColumn, row: row, makeIfNecessary: false) as? FavoriteCellView else {
            return false
        }
        return cell.subviews.contains { ($0 as? NSButton)?.isHidden == false }
    }

    @MainActor
    @Test func unchangedUpdatesAvoidReloadsAndIncrementalUpdatesTargetAffectedCells() throws {
        let (root, dbManager, tracks) = try Self.makeFixtureDB(trackCount: 60)
        defer { try? FileManager.default.removeItem(at: root) }

        var favorites: Set<Int64> = [tracks[0].trackId ?? -1]
        let listID = UUID()
        let make: (Track?, Bool, Int) -> TrackTable = { current, playing, rev in
            let state = TableState(
                currentTrack: current,
                isPlaying: playing,
                favoritesRevision: rev
            ) { $0.trackId.map(favorites.contains) ?? false }
            return Self.makeTrackTable(tracks: tracks, dbManager: dbManager, listID: listID, state: state)
        }
        let initial = make(tracks[0], true, 0)
        let coordinator = initial.makeCoordinator()
        let (scrollView, table) = Self.makeScrollView(coordinator: coordinator)
        coordinator.update(with: initial)
        table.layoutSubtreeIfNeeded()

        table.resetCounters()
        for _ in 0..<60 { coordinator.update(with: initial) }
        #expect(table.fullReloadCount == 0)
        #expect(table.incrementalReloads.isEmpty)

        Self.verifyPlaybackIncrementalReload(table: table, coordinator: coordinator, next: make(tracks[1], true, 0))

        if let secondID = tracks[1].trackId { favorites.insert(secondID) }
        Self.verifyFavoriteIncrementalReload(table: table, coordinator: coordinator, next: make(tracks[1], true, 1))
        _ = scrollView
    }

    @MainActor
    private static func verifyPlaybackIncrementalReload(
        table: CountingTrackTableView,
        coordinator: TrackTable.Coordinator,
        next: TrackTable
    ) {
        let titleCol = table.column(withIdentifier: NSUserInterfaceItemIdentifier("title"))
        #expect(Self.showsPlayingEqualizer(in: table, titleColumn: titleCol, row: 0))
        #expect(!Self.showsPlayingEqualizer(in: table, titleColumn: titleCol, row: 1))

        coordinator.update(with: next)
        table.layoutSubtreeIfNeeded()
        #expect(table.fullReloadCount == 0)
        #expect(table.incrementalReloads.count == 1)
        #expect(table.incrementalReloads.first?.rows == IndexSet([0, 1]))
        #expect(!Self.showsPlayingEqualizer(in: table, titleColumn: titleCol, row: 0))
        #expect(Self.showsPlayingEqualizer(in: table, titleColumn: titleCol, row: 1))
    }

    @MainActor
    private static func verifyFavoriteIncrementalReload(
        table: CountingTrackTableView,
        coordinator: TrackTable.Coordinator,
        next: TrackTable
    ) {
        let favCol = table.column(withIdentifier: NSUserInterfaceItemIdentifier("favorite"))
        #expect(!Self.showsFavoriteStar(in: table, favoriteColumn: favCol, row: 1))

        table.resetCounters()
        coordinator.update(with: next)
        table.layoutSubtreeIfNeeded()
        #expect(table.fullReloadCount == 0)
        #expect(table.incrementalReloads.count == 1)
        #expect(table.incrementalReloads.first?.columns == IndexSet(integer: favCol))
        #expect(Self.showsFavoriteStar(in: table, favoriteColumn: favCol, row: 1))
    }

    @MainActor
    @Test func columnMoveRefreshesLiveTrackRowViews() throws {
        let (root, dbManager, tracks) = try Self.makeFixtureDB(trackCount: 10)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = TableState(currentTrack: nil, isPlaying: false, favoritesRevision: 0) { $0.isFavorite }
        let initial = Self.makeTrackTable(tracks: tracks, dbManager: dbManager, listID: UUID(), state: state)
        let coordinator = initial.makeCoordinator()
        let (scrollView, table) = Self.makeScrollView(coordinator: coordinator)
        coordinator.update(with: initial)
        table.layoutSubtreeIfNeeded()

        let moreID = NSUserInterfaceItemIdentifier("more")
        let titleID = NSUserInterfaceItemIdentifier("title")
        let oldMore = table.column(withIdentifier: moreID)
        table.moveColumn(oldMore, toColumn: max(0, oldMore - 2))

        let expectedMore = table.column(withIdentifier: moreID)
        let expectedTitle = table.column(withIdentifier: titleID)
        var inspectedRows = 0
        table.enumerateAvailableRowViews { rowView, _ in
            guard let trackRow = rowView as? TrackRowView else { return }
            inspectedRows += 1
            #expect(trackRow.moreColumn == expectedMore)
            #expect(trackRow.titleColumn == expectedTitle)
        }
        #expect(inspectedRows > 0)
        _ = scrollView
    }
}
#endif
