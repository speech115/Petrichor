import AppKit
import SwiftUI

extension TrackTable.Coordinator {
    func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, tracks.indices.contains(row) else { return nil }
        let track = tracks[row]
        let isCurrent = isCurrentTrack(track)
        let font = NSFont.systemFont(ofSize: 13, weight: isCurrent ? .medium : .regular)
        let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: isCurrent ? .medium : .regular)

        switch tableColumn.identifier.rawValue {
        case "title":
            return titleCell(tableView, row: row, track: track, isCurrent: isCurrent)
        case "favorite":
            return favoriteCell(tableView, track: track)
        case "more":
            let cell = tableView.reusableCell(MoreCellView.self, id: "more")
            cell.configure { [weak self] button in self?.showMenu(forRow: row, from: button) }
            return cell
        case "artist", "album":
            return linkCell(tableView, columnID: tableColumn.identifier.rawValue, track: track, font: font)
        default:
            return textColumnCell(tableView, columnID: tableColumn.identifier.rawValue, track: track, font: font, digitFont: digitFont)
        }
    }

    private func titleCell(_ tableView: NSTableView, row: Int, track: Track, isCurrent: Bool) -> NSView {
        let cell = tableView.reusableCell(TrackTitleCellView.self, id: "title")
        let config = TrackTitleCellConfiguration(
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
        cell.configure(config)
        return cell
    }

    private func favoriteCell(_ tableView: NSTableView, track: Track) -> NSView {
        let cell = tableView.reusableCell(FavoriteCellView.self, id: "favorite")
        let isFavorite = parent.isFavorite(track)
        cell.configure(isFavorite: isFavorite) { [weak self] in
            self?.parent.onToggleFavorite(track, isFavorite)
        }
        return cell
    }

    private func linkCell(_ tableView: NSTableView, columnID: String, track: Track, font: NSFont) -> NSView {
        let cell = tableView.reusableCell(LinkCellView.self, id: columnID)
        if columnID == "artist" {
            cell.configure(text: track.displayArtist, font: font) { TrackContextMenu.goToArtist(of: track) }
        } else {
            cell.configure(text: track.displayAlbum, font: font) { TrackContextMenu.goToAlbum(of: track) }
        }
        return cell
    }

    private func textColumnCell(
        _ tableView: NSTableView,
        columnID: String,
        track: Track,
        font: NSFont,
        digitFont: NSFont
    ) -> NSView? {
        guard let spec = textColumnSpec(columnID: columnID, track: track, font: font, digitFont: digitFont) else {
            return nil
        }
        return textCell(tableView, columnID, spec.text, spec.font, spec.color, spec.alignment)
    }

    private struct TextColumnSpec {
        let text: String
        let font: NSFont
        let color: NSColor
        let alignment: NSTextAlignment
    }

    private func textColumnSpec(columnID: String, track: Track, font: NSFont, digitFont: NSFont) -> TextColumnSpec? {
        let trackNum = parent.showsTrackNumbers ? track.trackNumber.map(String.init) ?? "" : ""
        let discNum = track.discNumber.map(String.init) ?? ""
        let dateAdded = track.dateAdded.map { Self.dateFormatter.string(from: $0) } ?? ""
        let dur = HelperUtils.formattedDuration(track.duration)
        let map: [String: TextColumnSpec] = [
            "trackNumber": TextColumnSpec(text: trackNum, font: digitFont, color: .secondaryLabelColor, alignment: .right),
            "discNumber": TextColumnSpec(text: discNum, font: digitFont, color: .secondaryLabelColor, alignment: .left),
            "genre": TextColumnSpec(text: track.displayGenre, font: font, color: .labelColor, alignment: .left),
            "year": TextColumnSpec(text: track.displayYear, font: font, color: .labelColor, alignment: .left),
            "composer": TextColumnSpec(text: track.displayComposer, font: font, color: .labelColor, alignment: .left),
            "filename": TextColumnSpec(text: track.filename, font: font, color: .secondaryLabelColor, alignment: .left),
            "dateAdded": TextColumnSpec(text: dateAdded, font: font, color: .secondaryLabelColor, alignment: .left),
            "duration": TextColumnSpec(text: dur, font: digitFont, color: .secondaryLabelColor, alignment: .right)
        ]
        return map[columnID]
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = tableView.makeView(withIdentifier: TrackRowView.identifier, owner: nil) as? TrackRowView
            ?? TrackRowView()
        rowView.identifier = TrackRowView.identifier
        (rowView.titleColumn, rowView.textOffset) = separatorInset(in: tableView)
        rowView.isLastRow = row == tracks.count - 1
        return rowView
    }

    /// The separator starts where the title's text does: past the artwork
    /// or the play button, as in the Music app.
    private func separatorInset(in tableView: NSTableView) -> (column: Int, offset: CGFloat) {
        let rowSize = parent.layout == .album ? TableRowSize.compact : parent.rowSize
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
            shows("artist") ? nil : track.displayArtist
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

    @objc
    func doubleClicked() {
        guard let table, tracks.indices.contains(table.clickedRow) else { return }
        parent.onPrimaryAction(tracks[table.clickedRow])
    }

    func performPrimaryAction() {
        guard let table, let row = table.selectedRowIndexes.first, tracks.indices.contains(row) else { return }
        parent.onPrimaryAction(tracks[row])
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let table else { return }
        if menu === headerMenu {
            populateHeaderMenu(menu, table: table)
            return
        }
        let clicked = table.clickedRow
        let rows = tracks.indices.contains(clicked) && !table.selectedRowIndexes.contains(clicked)
            ? [clicked]
            : table.selectedRowIndexes
        guard !rows.isEmpty else { return }
        for item in parent.contextMenuItems(rows.map { tracks[$0] }) {
            menu.addItem(Self.menuItem(item))
        }
    }

    private func populateHeaderMenu(_ menu: NSMenu, table: NSTableView) {
        for column in table.tableColumns where !TrackColumn.fixedIDs.contains(column.identifier.rawValue) {
            let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.identifier.rawValue
            item.state = column.isHidden ? .off : .on
            menu.addItem(item)
        }
    }

    private static func menuItem(_ item: ContextMenuItem) -> NSMenuItem {
        switch item {
        case let .button(title, _, _, action):
            let menuItem = ClosureMenuItem(title: title, action: action)
            if let icon = item.icon {
                menuItem.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
                menuItem.preferredImageVisibility = .visible
            }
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
