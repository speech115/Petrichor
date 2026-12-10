import AppKit
import SwiftUI

/// The track list as an `NSTableView`. SwiftUI's `Table` hosts a SwiftUI view
/// per cell, and building those made every list take 150–300 ms to open.
struct TrackTable: NSViewRepresentable {
    /// The playlist or entity shown; a new one starts scrolled to the top.
    let listID: UUID?
    let tracks: [Track]
    @Binding var selection: Set<Track.ID>
    @Binding var sortOrder: [KeyPathComparator<Track>]
    let isCustomSort: Bool
    let layout: TrackTableLayout
    let rowSize: TableRowSize
    let showsTrackNumbers: Bool
    let database: DatabaseManager
    let currentTrack: Track?
    let isPlaying: Bool
    var favoritesRevision: Int = 0
    let isFavorite: (Track) -> Bool
    let onPlayTrack: (Track) -> Void
    let onTogglePlayPause: () -> Void
    let onPrimaryAction: (Track) -> Void
    let onToggleFavorite: (Track, Bool) -> Void
    let contextMenuItems: ([Track]) -> [ContextMenuItem]
    /// A page header that scrolls with the rows, so the whole page scrolls.
    var pageHeader: AnyView?
    /// Text under the last row that scrolls with the page.
    var pageFooter: AnyView?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TrackScrollView {
        let coordinator = context.coordinator
        let table = makeTableView(coordinator: coordinator)
        let header = makeHeaderView(for: table, coordinator: coordinator)

        coordinator.applyColumnVisibility(to: table)
        // Connected after the autosave name: restoring the saved columns also
        // restores a saved sort, which must not reach the app's sort state.
        table.dataSource = coordinator
        table.delegate = coordinator

        let scrollView = TrackScrollView(header: header, table: table)
        coordinator.table = table
        coordinator.refreshColumnMetadata(in: table)
        coordinator.appliedRowSize = rowSize
        coordinator.applySortIndicator()
        scrollView.setPageHeader(pageHeader)
        scrollView.setPageFooter(pageFooter)
        return scrollView
    }

    func updateNSView(_ scrollView: TrackScrollView, context: Context) {
        scrollView.setPageHeader(pageHeader)
        scrollView.setPageFooter(pageFooter)
        context.coordinator.update(with: self)
    }

    private func makeTableView(coordinator: Coordinator) -> TrackNSTableView {
        let table = TrackNSTableView()
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = .separatorColor
        table.intercellSpacing = NSSize(width: 3, height: table.intercellSpacing.height)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = layout == .standard
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = rowSize.rowHeight
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.onReturn = { [weak coordinator] in coordinator?.performPrimaryAction() }

        let menu = NSMenu()
        menu.delegate = coordinator
        table.menu = menu

        for column in TrackColumn.all {
            table.addTableColumn(column.makeTableColumn(sortable: layout == .standard))
        }
        table.headerView = nil
        return table
    }

    private func makeHeaderView(for table: TrackNSTableView, coordinator: Coordinator) -> NSTableHeaderView? {
        guard layout == .standard else { return nil }
        table.autosaveName = "TrackTableSongs"
        table.autosaveTableColumns = true
        let headerView = TrackHeaderView()
        headerView.tableView = table
        let headerMenu = NSMenu()
        headerMenu.delegate = coordinator
        headerView.menu = headerMenu
        coordinator.headerMenu = headerMenu
        return headerView
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: TrackTable
        weak var table: NSTableView?
        /// The column header's menu, which toggles columns.
        weak var headerMenu: NSMenu?
        var tracks: [Track]
        var appliedRowSize: TableRowSize
        var isApplyingState = false
        /// A new list opens at its first row once its tracks arrive.
        var scrollsToTopOnLoad = true
        /// Cached column indices and visibility flags updated when columns change.
        var titleColumnIndex = -1
        var moreColumnIndex = -1
        var favoriteColumnIndex = -1
        var showsAlbumColumn = false
        var showsArtistColumn = false

        init(_ parent: TrackTable) {
            self.parent = parent
            self.tracks = parent.tracks
            self.appliedRowSize = parent.rowSize
        }

        func update(with parent: TrackTable) {
            let oldTracks = tracks
            let oldParent = self.parent
            self.parent = parent
            tracks = parent.tracks
            guard let table else { return }

            if oldParent.listID != parent.listID { scrollsToTopOnLoad = true }
            applyTableChanges(table: table, oldParent: oldParent, oldTracks: oldTracks)

            if parent.selection != selectedIDs() { applySelection() }
            applySortIndicator()
        }

        private func applyTableChanges(table: NSTableView, oldParent: TrackTable, oldTracks: [Track]) {
            if appliedRowSize != parent.rowSize {
                appliedRowSize = parent.rowSize
                table.rowHeight = parent.rowSize.rowHeight
                reloadAll()
            } else if didTrackIdentityOrNumberingChange(oldParent: oldParent, oldTracks: oldTracks) {
                if parent.layout == .album {
                    applyColumnVisibility(to: table)
                    let width = table.enclosingScrollView?.contentView.bounds.width ?? table.bounds.width
                    (table as? TrackNSTableView)?.fitColumns(to: width)
                }
                reloadAll()
            } else {
                applyIncrementalUpdates(oldParent: oldParent)
            }
        }

        private func didTrackIdentityOrNumberingChange(oldParent: TrackTable, oldTracks: [Track]) -> Bool {
            oldParent.showsTrackNumbers != parent.showsTrackNumbers
                || oldTracks.count != tracks.count
                || !oldTracks.elementsEqual(tracks) { $0.id == $1.id }
        }

        /// Keeps the existing row views and refills them: a full `reloadData`
        /// tears every row down and rebuilds it, which is most of a list switch.
        func reloadAll() {
            guard let table else { return }
            isApplyingState = true
            table.noteNumberOfRowsChanged()
            isApplyingState = false
            if scrollsToTopOnLoad, !tracks.isEmpty {
                scrollsToTopOnLoad = false
                (table.enclosingScrollView as? TrackScrollView)?.scrollToTop()
            }
            reloadVisibleRows()
            applySelection()
        }

        /// Refills every row that has a view, including the ones prepared just
        /// outside the visible area for scrolling.
        func reloadVisibleRows(columns: IndexSet? = nil) {
            guard let table else { return }
            let visible = table.rows(in: table.preparedContentRect.union(table.visibleRect))
            guard visible.length > 0 else { return }
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                columnIndexes: columns ?? IndexSet(integersIn: 0..<table.numberOfColumns)
            )
        }

        func selectedIDs() -> Set<Track.ID> {
            guard let table else { return [] }
            return Set(table.selectedRowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
        }

        func applySelection() {
            guard let table else { return }
            let selection = parent.selection
            let rows = selection.isEmpty
                ? IndexSet()
                : IndexSet(tracks.indices.filter { selection.contains(tracks[$0].id) })
            guard rows != table.selectedRowIndexes else { return }
            isApplyingState = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isApplyingState = false
        }

        func applySortIndicator() {
            guard let table, parent.layout == .standard else { return }
            let current = NSSortDescriptor(
                key: TrackSortField.detect(from: parent.sortOrder).rawValue,
                ascending: TrackSortField.isAscending(from: parent.sortOrder)
            )
            let descriptors = parent.isCustomSort ? [] : [current]
            guard table.sortDescriptors != descriptors else { return }
            isApplyingState = true
            table.sortDescriptors = descriptors
            isApplyingState = false
        }

        private var visibleColumnIDs: Set<String> {
            switch parent.layout {
            case .standard:
                return Set(TrackColumn.storedVisibleIDs())
            case .album:
                var ids: Set<String> = ["favorite", "title", "duration", "more"]
                if parent.showsTrackNumbers { ids.insert("trackNumber") }
                if Set(tracks.map(\.displayArtist)).count > 1 { ids.insert("artist") }
                return ids
            }
        }

        func applyColumnVisibility(to table: NSTableView) {
            let visible = visibleColumnIDs
            for column in table.tableColumns {
                column.isHidden = !visible.contains(column.identifier.rawValue)
            }
            refreshColumnMetadata(in: table)
        }

        @objc
        func toggleColumn(_ sender: NSMenuItem) {
            guard let table, let id = sender.representedObject as? String,
                  let column = table.tableColumns.first(where: { $0.identifier.rawValue == id }) else { return }
            column.isHidden.toggle()
            refreshColumnMetadata(in: table)
            TrackColumn.storeVisibleIDs(table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue))
            let width = table.enclosingScrollView?.contentView.bounds.width ?? table.bounds.width
            (table as? TrackNSTableView)?.fitColumns(to: width)
            table.reloadData()
            table.enclosingScrollView?.needsLayout = true
        }
    }
}
