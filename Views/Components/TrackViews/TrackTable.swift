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
    let isFavorite: (Track) -> Bool
    let onPlayTrack: (Track) -> Void
    let onTogglePlayPause: () -> Void
    let onPrimaryAction: (Track) -> Void
    let onToggleFavorite: (Track, Bool) -> Void
    let contextMenuItems: ([Track]) -> [ContextMenuItem]

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> TrackTableContainer {
        let coordinator = context.coordinator
        let table = TrackNSTableView()
        // Edge to edge, as the Music app's song list: a square selection
        // across the whole page, the margins kept by the outer columns.
        table.style = .fullWidth
        table.backgroundColor = .clear
        // The table's own horizontal grid instead of zebra stripes; each row
        // view starts its line at the title's text, as the Music app's lists.
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = .separatorColor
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

        // The column titles sit above the scrolling rows, not over them: a
        // header inside the scroll view floats over the rows on a system bar,
        // and the Music app's list has no bar. It is still AppKit's header
        // view, so sorting, column dragging and its menu work as before.
        table.headerView = nil
        var header: NSTableHeaderView?
        if layout == .standard {
            table.autosaveName = "TrackTableSongs"
            table.autosaveTableColumns = true
            let headerView = TrackHeaderView()
            headerView.tableView = table
            let headerMenu = NSMenu()
            headerMenu.delegate = coordinator
            headerView.menu = headerMenu
            coordinator.headerMenu = headerMenu
            header = headerView
        }
        coordinator.applyColumnVisibility(to: table)
        // Connected after the autosave name: restoring the saved columns also
        // restores a saved sort, which must not reach the app's sort state.
        table.dataSource = coordinator
        table.delegate = coordinator

        let scrollView = NSScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        // Rows scroll on under the floating player, and the last one stops above it.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: PlayerView.reservedHeight, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: PlayerView.reservedHeight, right: 0)
        coordinator.table = table
        coordinator.appliedRowSize = rowSize
        coordinator.applySortIndicator()
        return TrackTableContainer(header: header, scrollView: scrollView)
    }

    func updateNSView(_ container: TrackTableContainer, context: Context) {
        context.coordinator.update(with: self)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: TrackTable
        weak var table: NSTableView?
        /// The column header's menu, which toggles columns.
        weak var headerMenu: NSMenu?
        var tracks: [Track]
        var appliedRowSize: TableRowSize
        private var isApplyingState = false
        /// A new list opens at its first row once its tracks arrive.
        private var scrollsToTopOnLoad = true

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

            if oldParent.listID != parent.listID {
                scrollsToTopOnLoad = true
            }

            if appliedRowSize != parent.rowSize {
                appliedRowSize = parent.rowSize
                table.rowHeight = parent.rowSize.rowHeight
                reloadAll()
            } else if oldTracks.count != tracks.count || !oldTracks.elementsEqual(tracks, by: { $0.id == $1.id }) {
                reloadAll()
            } else if oldParent.showsTrackNumbers != parent.showsTrackNumbers {
                reloadAll()
            } else {
                // Same rows: refresh what is on screen (playing state, favorites).
                reloadVisibleRows()
            }

            if parent.selection != selectedIDs() {
                applySelection()
            }
            applySortIndicator()
        }

        /// Keeps the existing row views and refills them: a full `reloadData`
        /// tears every row down and rebuilds it, which is most of a list switch.
        private func reloadAll() {
            guard let table else { return }
            // Rows dropped past the new end must not report a selection change.
            isApplyingState = true
            table.noteNumberOfRowsChanged()
            isApplyingState = false
            if scrollsToTopOnLoad, !tracks.isEmpty {
                scrollsToTopOnLoad = false
                table.scrollRowToVisible(0)
            }
            reloadVisibleRows()
            applySelection()
        }

        /// Refills every row that has a view, including the ones prepared just
        /// outside the visible area for scrolling.
        private func reloadVisibleRows(columns: IndexSet? = nil) {
            guard let table else { return }
            let visible = table.rows(in: table.preparedContentRect.union(table.visibleRect))
            guard visible.length > 0 else { return }
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                columnIndexes: columns ?? IndexSet(integersIn: 0..<table.numberOfColumns)
            )
        }

        private func selectedIDs() -> Set<Track.ID> {
            guard let table else { return [] }
            return Set(table.selectedRowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
        }

        private func applySelection() {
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

        // MARK: Column visibility

        private var visibleColumnIDs: Set<String> {
            switch parent.layout {
            case .standard:
                return Set(TrackColumn.storedVisibleIDs())
            case .album:
                return ["trackNumber", "title", "artist", "duration", "more"]
            }
        }

        func applyColumnVisibility(to table: NSTableView) {
            let visible = visibleColumnIDs
            for column in table.tableColumns {
                column.isHidden = !visible.contains(column.identifier.rawValue)
            }
        }

        @objc
        private func toggleColumn(_ sender: NSMenuItem) {
            guard let table, let id = sender.representedObject as? String,
                  let column = table.tableColumns.first(where: { $0.identifier.rawValue == id }) else { return }
            column.isHidden.toggle()
            TrackColumn.storeVisibleIDs(table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue))
            (table as? TrackNSTableView)?.fitColumns(to: table.enclosingScrollView?.contentView.bounds.width ?? table.bounds.width)
            // The subtitle drops what a visible column shows; the separators follow the title.
            table.reloadData()
            // The header lives in the container, outside the scroll view.
            table.enclosingScrollView?.superview?.needsLayout = true
        }

        // MARK: Data source and delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            tracks.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, tracks.indices.contains(row) else { return nil }
            let track = tracks[row]
            let isCurrent = isCurrentTrack(track)
            let font = NSFont.systemFont(ofSize: 13, weight: isCurrent ? .medium : .regular)
            let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: isCurrent ? .medium : .regular)

            switch tableColumn.identifier.rawValue {
            case "title":
                let cell = tableView.reusableCell(TrackTitleCellView.self, id: "title")
                cell.configure(
                    track: track,
                    rowSize: parent.layout == .album ? .compact : parent.rowSize,
                    isCurrent: isCurrent,
                    isPlaying: isCurrent && parent.isPlaying,
                    isSelected: tableView.isRowSelected(row),
                    subtitle: subtitle(for: track),
                    database: parent.database
                ) { [weak self] in
                    guard let self else { return }
                    if self.isCurrentTrack(track) {
                        self.parent.onTogglePlayPause()
                    } else {
                        self.parent.onPlayTrack(track)
                    }
                }
                return cell
            case "favorite":
                let cell = tableView.reusableCell(FavoriteCellView.self, id: "favorite")
                let isFavorite = parent.isFavorite(track)
                cell.configure(isFavorite: isFavorite) { [weak self] in
                    self?.parent.onToggleFavorite(track, isFavorite)
                }
                return cell
            case "more":
                let cell = tableView.reusableCell(MoreCellView.self, id: "more")
                cell.configure { [weak self] button in
                    self?.showMenu(forRow: row, from: button)
                }
                return cell
            case "artist":
                let cell = tableView.reusableCell(LinkCellView.self, id: "artist")
                cell.configure(text: track.displayArtist, font: font) { TrackContextMenu.goToArtist(of: track) }
                return cell
            case "album":
                let cell = tableView.reusableCell(LinkCellView.self, id: "album")
                cell.configure(text: track.displayAlbum, font: font) { TrackContextMenu.goToAlbum(of: track) }
                return cell
            case "trackNumber":
                let text = parent.showsTrackNumbers ? track.trackNumber.map(String.init) ?? "" : ""
                return textCell(tableView, "trackNumber", text, digitFont, .secondaryLabelColor, .right)
            case "discNumber":
                return textCell(tableView, "discNumber", track.discNumber.map(String.init) ?? "", digitFont, .secondaryLabelColor)
            case "genre":
                return textCell(tableView, "genre", track.displayGenre, font, .labelColor)
            case "year":
                return textCell(tableView, "year", track.displayYear, font, .labelColor)
            case "composer":
                return textCell(tableView, "composer", track.displayComposer, font, .labelColor)
            case "filename":
                return textCell(tableView, "filename", track.filename, font, .secondaryLabelColor)
            case "dateAdded":
                let text = track.dateAdded.map { Self.dateFormatter.string(from: $0) } ?? ""
                return textCell(tableView, "dateAdded", text, font, .secondaryLabelColor)
            case "duration":
                let text = HelperUtils.formattedDuration(track.duration)
                return textCell(tableView, "duration", text, digitFont, .secondaryLabelColor, .right)
            default:
                return nil
            }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = tableView.makeView(withIdentifier: TrackRowView.identifier, owner: nil) as? TrackRowView
                ?? TrackRowView()
            rowView.identifier = TrackRowView.identifier
            (rowView.titleColumn, rowView.textOffset) = separatorInset(in: tableView)
            return rowView
        }

        /// The separator starts where the title's text does: past the artwork
        /// or the play button, as in the Music app.
        private func separatorInset(in tableView: NSTableView) -> (column: Int, offset: CGFloat) {
            let rowSize = parent.layout == .album ? TableRowSize.compact : parent.rowSize
            // The label's own inset puts the glyphs 2 pt past its frame.
            return (
                tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("title")),
                TrackTitleCellView.textOffset(for: rowSize) + 2
            )
        }

        /// "Album — Artist" under the title, as in the Music app's song lists,
        /// leaving out what a visible column already shows.
        private func subtitle(for track: Track) -> String? {
            guard parent.layout == .standard, parent.rowSize == .expanded, let table else { return nil }
            let shows = { (id: String) in
                table.tableColumns.contains { $0.identifier.rawValue == id && !$0.isHidden }
            }
            let parts = [
                shows("album") ? nil : track.displayAlbum,
                shows("artist") ? nil : track.displayArtist,
            ].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " — ")
        }

        /// The "…" button's menu: the row's own, or the selection's when the row is part of it.
        private func showMenu(forRow row: Int, from button: NSView) {
            guard let table, tracks.indices.contains(row) else { return }
            let rows = table.selectedRowIndexes.contains(row) ? table.selectedRowIndexes : [row]
            let menu = NSMenu()
            for item in parent.contextMenuItems(rows.map { tracks[$0] }) {
                menu.addItem(Self.menuItem(item))
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }

        private func textCell(
            _ tableView: NSTableView,
            _ id: String,
            _ text: String,
            _ font: NSFont,
            _ color: NSColor,
            _ alignment: NSTextAlignment = .left
        ) -> NSView {
            let cell = tableView.reusableCell(TextCellView.self, id: id)
            cell.label.stringValue = text
            cell.label.font = font
            cell.label.textColor = color
            cell.label.alignment = alignment
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            // Title cells show a play button on selected rows.
            if let titleIndex = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "title" }) {
                reloadVisibleRows(columns: [titleIndex])
            }
            guard !isApplyingState else { return }
            parent.selection = selectedIDs()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isApplyingState,
                  let descriptor = tableView.sortDescriptors.first,
                  let key = descriptor.key,
                  let field = TrackSortField(rawValue: key) else { return }
            parent.sortOrder = [field.getComparator(ascending: descriptor.ascending)]
        }

        // MARK: Actions

        @objc
        func doubleClicked() {
            guard let table, tracks.indices.contains(table.clickedRow) else { return }
            parent.onPrimaryAction(tracks[table.clickedRow])
        }

        func performPrimaryAction() {
            guard let table, let row = table.selectedRowIndexes.first, tracks.indices.contains(row) else { return }
            parent.onPrimaryAction(tracks[row])
        }

        // MARK: Menus

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table else { return }
            if menu === headerMenu {
                for column in table.tableColumns where !TrackColumn.fixedIDs.contains(column.identifier.rawValue) {
                    let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = column.identifier.rawValue
                    item.state = column.isHidden ? .off : .on
                    menu.addItem(item)
                }
                return
            }
            // A right click acts on the clicked row, or on the selection it belongs to;
            // a menu opened from the keyboard or VoiceOver acts on the selection.
            let clicked = table.clickedRow
            let rows = tracks.indices.contains(clicked) && !table.selectedRowIndexes.contains(clicked)
                ? [clicked]
                : table.selectedRowIndexes
            guard !rows.isEmpty else { return }
            for item in parent.contextMenuItems(rows.map { tracks[$0] }) {
                menu.addItem(Self.menuItem(item))
            }
        }

        private static func menuItem(_ item: ContextMenuItem) -> NSMenuItem {
            switch item {
            case let .button(title, _, _, action):
                let menuItem = ClosureMenuItem(title: title, action: action)
                menuItem.image = item.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                return menuItem
            case let .menu(title, _, items):
                let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                menuItem.image = item.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                let submenu = NSMenu(title: title)
                items.forEach { submenu.addItem(Self.menuItem($0)) }
                menuItem.submenu = submenu
                return menuItem
            case .divider:
                return .separator()
            }
        }

        // MARK: Helpers

        private func isCurrentTrack(_ track: Track) -> Bool {
            guard let current = parent.currentTrack else { return false }
            if let currentID = current.trackId, let trackID = track.trackId {
                return currentID == trackID
            }
            return current.url.path == track.url.path
        }

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter
        }()
    }
}

// MARK: - Columns

/// The columns open as the Music app's song list: a favorite star in the
/// gutter, Song (title over "Album — Artist"), Time and a "…" button. The
/// rest can be turned on from the header's menu.
private struct TrackColumn {
    let id: String
    let title: String
    /// Nil for a column that does not sort (the "…" button).
    let field: TrackSortField?
    let minWidth: CGFloat
    var width: CGFloat?
    var maxWidth: CGFloat?
    let isVisibleByDefault: Bool

    /// Always shown and left out of the header's column menu.
    static let fixedIDs: Set<String> = ["title", "more"]

    static let all: [TrackColumn] = [
        TrackColumn(id: "trackNumber", title: "#", field: .trackNumber, minWidth: 20, width: 28, maxWidth: 44, isVisibleByDefault: false),
        TrackColumn(id: "favorite", title: "", field: .favorite, minWidth: 23, width: 23, maxWidth: 23, isVisibleByDefault: true),
        TrackColumn(id: "discNumber", title: String(localized: "Disc"), field: .discNumber, minWidth: 20, isVisibleByDefault: false),
        TrackColumn(id: "title", title: String(localized: "Song"), field: .title, minWidth: 200, width: 600, isVisibleByDefault: true),
        TrackColumn(id: "artist", title: String(localized: "Artist"), field: .artist, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "album", title: String(localized: "Album"), field: .album, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "genre", title: String(localized: "Genre"), field: .genre, minWidth: 80, isVisibleByDefault: false),
        TrackColumn(id: "year", title: String(localized: "Year"), field: .year, minWidth: 40, isVisibleByDefault: false),
        TrackColumn(id: "composer", title: String(localized: "Composer"), field: .composer, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(id: "filename", title: String(localized: "Filename"), field: .filename, minWidth: 200, isVisibleByDefault: false),
        TrackColumn(id: "dateAdded", title: String(localized: "Date Added"), field: .dateAdded, minWidth: 100, isVisibleByDefault: false),
        TrackColumn(
            id: "duration",
            title: String(localized: "Time"),
            field: .duration,
            minWidth: 56,
            width: 56,
            maxWidth: 56,
            isVisibleByDefault: true
        ),
        // The "…" and the page's right margin after it.
        TrackColumn(id: "more", title: "", field: nil, minWidth: 56, width: 56, maxWidth: 56, isVisibleByDefault: true),
    ]

    func makeTableColumn(sortable: Bool) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        let headerCell = TrackHeaderCell(textCell: title)
        headerCell.drawsLeadingDivider = id == "duration"
        column.headerCell = headerCell
        column.title = title
        column.minWidth = minWidth
        column.width = width ?? minWidth * 1.5
        if let maxWidth { column.maxWidth = maxWidth }
        // Fixed-width columns stay put; the table's width goes to the others.
        if let maxWidth, maxWidth <= column.width { column.resizingMask = [] }
        if id == "duration" { column.headerCell.alignment = .right }
        if sortable, let field {
            column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
        }
        return column
    }

    private static let visibleKey = "trackTableSongColumns"

    static func storedVisibleIDs() -> [String] {
        let stored = UserDefaults.standard.stringArray(forKey: visibleKey) ?? all.filter(\.isVisibleByDefault).map(\.id)
        return stored + fixedIDs
    }

    static func storeVisibleIDs(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: visibleKey)
    }
}

// MARK: - Table and rows

private final class TrackNSTableView: NSTableView {
    var onReturn: (() -> Void)?

    private var fittedWidth: CGFloat = 0

    override func layout() {
        super.layout()
        // Columns are added before the table has a width; fit them once it
        // does, and again whenever the window changes it.
        guard let width = enclosingScrollView?.contentView.bounds.width, width > 0, width != fittedWidth else { return }
        fittedWidth = width
        fitColumns(to: width)
    }

    /// Song takes whatever the other visible columns leave, as in the Music
    /// app, so the "…" column never falls off the right edge.
    func fitColumns(to width: CGFloat) {
        let visible = tableColumns.filter { !$0.isHidden }
        guard let title = visible.first(where: { $0.identifier.rawValue == "title" }) else { return }
        let spacing = intercellSpacing.width * CGFloat(visible.count)
        let others = visible.filter { $0 !== title }.reduce(0) { $0 + $1.width }
        title.width = max(title.minWidth, width - spacing - others)
    }

    /// Lets a click on an artist or album name reach its cell instead of selecting the row.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let link = responder as? LinkCellView, let event, event.type == .leftMouseDown {
            return link.isOverText(event)
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func keyDown(with event: NSEvent) {
        // Return and Enter play the selection, as the SwiftUI table's primary action did.
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private extension NSTableView {
    func reusableCell<Cell: NSTableCellView>(_ type: Cell.Type, id: String) -> Cell {
        let identifier = NSUserInterfaceItemIdentifier(id)
        if let cell = makeView(withIdentifier: identifier, owner: nil) as? Cell {
            return cell
        }
        let cell = Cell()
        cell.identifier = identifier
        return cell
    }
}

private extension NSImage {
    /// Configured symbols are looked up once: resolving one per cell shows up when a list opens.
    @MainActor private static var symbols: [String: NSImage] = [:]

    @MainActor
    static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let key = "\(name)-\(size)"
        if let image = symbols[key] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        symbols[key] = image
        return image
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, action handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor
    @objc
    private func run() {
        handler()
    }
}

// MARK: - Cells

private class TextCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.maximumNumberOfLines = 1
        addSubview(label)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 2, y: (bounds.height - height) / 2, width: bounds.width - 4, height: height)
    }
}

/// Artist and album names: underlined with a pointing hand on hover, as in Apple Music.
private final class LinkCellView: TextCellView {
    private var action: (() -> Void)?
    private var text = ""
    private var font = NSFont.systemFont(ofSize: 13)
    private var isHovered = false {
        didSet { if oldValue != isHovered { render() } }
    }
    private var trackingArea: NSTrackingArea?
    /// Measured once per configure: AppKit asks for tracking areas and cursor
    /// rects on every scroll step, and laying out the text each time showed
    /// up in scrolling profiles.
    private var textWidth: CGFloat = 0

    func configure(text: String, font: NSFont, action: @escaping () -> Void) {
        self.text = text
        self.font = font
        self.action = action
        textWidth = NSAttributedString(string: text, attributes: [.font: font]).size().width
        isHovered = false
        render()
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    private func render() {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if isHovered { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
    }

    private var textRect: NSRect {
        let width = min(textWidth + 4, label.frame.width)
        return NSRect(x: label.frame.minX, y: label.frame.minY, width: width, height: label.frame.height)
    }

    override func layout() {
        super.layout()
        updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: textRect, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(textRect, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    func isOverText(_ event: NSEvent) -> Bool {
        textRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The cell, not its label, takes the click, so the table asks the cell.
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        if isOverText(event) {
            action?()
        } else {
            super.mouseDown(with: event)
        }
    }
}

private final class FavoriteCellView: NSTableCellView {
    private let button = NSButton()
    private var action: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(tapped)
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Drawn in yellow, not as a template: it stays yellow on a selected
    /// row, as in the Music app.
    private static let star: NSImage? = NSImage(systemSymbolName: Icons.starFill, accessibilityDescription: nil)?
        .withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.systemYellow]))
        )

    /// The Music app marks a favorite with a star in the gutter and leaves
    /// the other rows blank; a click on the star takes the favorite back.
    func configure(isFavorite: Bool, action: @escaping () -> Void) {
        self.action = action
        button.isHidden = !isFavorite
        button.image = Self.star
        button.setAccessibilityLabel(String(localized: "Remove from Favorites"))
    }

    override func layout() {
        super.layout()
        // 20 pt from the star's center to the artwork, as in the Music app.
        button.frame = NSRect(x: bounds.maxX - 12, y: bounds.minY, width: 12, height: bounds.height)
    }

    @objc
    private func tapped() {
        action?()
    }
}

/// The "…" at a row's end, opening the row's menu as the Music app's does.
private final class MoreCellView: NSTableCellView {
    private let button = NSButton()
    private var action: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = .symbol("ellipsis", size: 13)
        button.contentTintColor = .labelColor
        button.target = self
        button.action = #selector(tapped)
        button.setAccessibilityLabel(String(localized: "More"))
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(action: @escaping (NSView) -> Void) {
        self.action = action
    }

    override func layout() {
        super.layout()
        button.frame = NSRect(x: 4, y: bounds.minY, width: 24, height: bounds.height)
    }

    @objc
    private func tapped() {
        action?(button)
    }
}

/// A row with its separator starting at the title's text.
private final class TrackRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("trackRow")

    /// The title cell's column and its text's offset in the cell.
    var titleColumn = -1
    var textOffset: CGFloat = 0 {
        didSet { if oldValue != textOffset { needsDisplay = true } }
    }

    /// Measured from the title cell itself: the table style insets cells
    /// inside their columns by its own padding.
    private var separatorInset: CGFloat {
        guard titleColumn >= 0, let cell = view(atColumn: titleColumn) as? NSView else { return 0 }
        return cell.frame.minX + textOffset
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    /// AppKit's override point for the grid's horizontal line: the same line
    /// in the table's grid color, from the title's text to the row's end.
    override func drawSeparator(in dirtyRect: NSRect) {
        // The selection's own fill marks the row; a line through it would not.
        guard !isSelected else { return }
        let gridColor = (superview as? NSTableView)?.gridColor ?? .separatorColor
        gridColor.setFill()
        let height = 1 / (window?.backingScaleFactor ?? 2)
        // The line stops just past the "…", as in the Music app.
        let end = bounds.width - 32
        NSRect(x: separatorInset, y: bounds.maxY - height, width: max(0, end - separatorInset), height: height).fill()
    }
}

/// Artwork with a play/pause overlay on the current or selected row, then the
/// title over the "Album — Artist" line.
private final class TrackTitleCellView: NSTableCellView {
    private let artwork = NSImageView()
    private let placeholder = NSImageView()
    private let dimmer = NSView()
    private let playButton = NSButton()
    private let label = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var rowSize: TableRowSize = .expanded
    private var trackKey: String?
    private var artworkTask: Task<Void, Never>?
    private var action: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.wantsLayer = true
        artwork.layer?.cornerRadius = 4
        artwork.layer?.masksToBounds = true
        artwork.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.2).cgColor

        placeholder.image = .symbol(Icons.musicNote, size: 18)
        placeholder.contentTintColor = .secondaryLabelColor

        dimmer.wantsLayer = true
        dimmer.layer?.cornerRadius = 4
        dimmer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor

        playButton.isBordered = false
        playButton.imagePosition = .imageOnly
        playButton.target = self
        playButton.action = #selector(tapped)

        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = .secondaryLabelColor

        [artwork, placeholder, dimmer, playButton, label, subtitleLabel].forEach(addSubview)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // swiftlint:disable:next function_parameter_count
    func configure(
        track: Track,
        rowSize: TableRowSize,
        isCurrent: Bool,
        isPlaying: Bool,
        isSelected: Bool,
        subtitle: String?,
        database: DatabaseManager,
        action: @escaping () -> Void
    ) {
        self.rowSize = rowSize
        self.action = action
        label.stringValue = track.title
        label.font = .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = subtitle == nil

        let expanded = rowSize == .expanded
        let showsButton = isCurrent || isSelected
        artwork.isHidden = !expanded
        dimmer.isHidden = !(expanded && showsButton)
        playButton.isHidden = !showsButton
        let symbol = isCurrent && isPlaying ? Icons.pauseFill : Icons.playFill
        playButton.image = .symbol(symbol, size: expanded ? 20 : 14)
        playButton.contentTintColor = expanded ? .white : .labelColor

        if expanded {
            loadArtwork(for: track, database: database)
        } else {
            placeholder.isHidden = true
            artworkTask?.cancel()
        }
        needsLayout = true
    }

    private func loadArtwork(for track: Track, database: DatabaseManager) {
        let key = track.id
        let changed = key != trackKey
        trackKey = key
        if let cached = TrackArtworkCache.shared.getCachedImage(for: track) {
            artworkTask?.cancel()
            setArtwork(cached)
            return
        }
        guard changed || artwork.image == nil else { return }
        artworkTask?.cancel()
        setArtwork(nil)
        let albumId = track.albumId
        let trackId = track.trackId
        artworkTask = Task { [weak self] in
            let image = await TrackArtworkCache.shared.loadImage(for: track) {
                database.getArtworkData(albumId: albumId, trackId: trackId)
            }
            guard !Task.isCancelled, let self, self.trackKey == key else { return }
            self.setArtwork(image)
        }
    }

    private func setArtwork(_ image: PlatformImage?) {
        artwork.image = image
        placeholder.isHidden = image != nil || rowSize != .expanded
    }

    /// Where the title's text starts in the cell, for the row's separator.
    static func textOffset(for rowSize: TableRowSize) -> CGFloat {
        rowSize == .expanded ? ViewDefaults.listArtworkSize + 10 : 20 + 8
    }

    override func layout() {
        super.layout()
        let midY = bounds.midY
        var x: CGFloat = 0
        if rowSize == .expanded {
            let size = ViewDefaults.listArtworkSize
            let box = NSRect(x: x, y: midY - size / 2, width: size, height: size)
            artwork.frame = box
            dimmer.frame = box
            placeholder.frame = box
            playButton.frame = box
        } else {
            playButton.frame = NSRect(x: x, y: midY - 10, width: 20, height: 20)
        }
        x += Self.textOffset(for: rowSize)
        let width = max(0, bounds.width - x - 2)
        let height = label.intrinsicContentSize.height
        if subtitleLabel.isHidden {
            label.frame = NSRect(x: x, y: midY - height / 2, width: width, height: height)
        } else {
            // Two lines centered together; the cell is flipped-less, so y grows upward.
            let subtitleHeight = subtitleLabel.intrinsicContentSize.height
            let top = midY + (height + subtitleHeight) / 2
            label.frame = NSRect(x: x, y: top - height, width: width, height: height)
            subtitleLabel.frame = NSRect(x: x, y: top - height - subtitleHeight, width: width, height: subtitleHeight)
        }
    }

    @objc
    private func tapped() {
        action?()
    }
}

// MARK: - Header above the rows

/// The column header over the scroll view, so rows never pass beneath it.
final class TrackTableContainer: NSView {
    private let header: NSTableHeaderView?
    let scrollView: NSScrollView
    private var observers: [NSObjectProtocol] = []

    init(header: NSTableHeaderView?, scrollView: NSScrollView) {
        self.header = header
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(scrollView)
        if let header {
            addSubview(header)
            // Detached from the scroll view, the header no longer hears of
            // column changes from it.
            let center = NotificationCenter.default
            for name in [NSTableView.columnDidResizeNotification, NSTableView.columnDidMoveNotification] {
                observers.append(center.addObserver(forName: name, object: header.tableView, queue: .main) { [weak header] _ in
                    MainActor.assumeIsolated { header?.needsDisplay = true }
                })
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let headerHeight: CGFloat = header == nil ? 0 : 28
        header?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        scrollView.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: bounds.height - headerHeight)
        header?.needsDisplay = true
    }
}

/// AppKit's header view drawing only its cells: no bar behind the titles,
/// as the Music app's list.
private final class TrackHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            column.headerCell.draw(withFrame: rect, in: self)
        }
    }
}
