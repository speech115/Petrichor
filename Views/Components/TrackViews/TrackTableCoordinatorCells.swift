import AppKit
import SwiftUI

extension TrackTable.Coordinator {
    func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

    private static let regularFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private static let mediumFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let regularDigitFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private static let mediumDigitFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, tracks.indices.contains(row) else { return nil }
        let track = tracks[row]
        let isCurrent = isCurrentTrack(track)
        let font = isCurrent ? Self.mediumFont : Self.regularFont
        let digitFont = isCurrent ? Self.mediumDigitFont : Self.regularDigitFont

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

    private typealias TextColumnBuilder = (Track, Bool, NSFont, NSFont) -> TextColumnSpec

    private static let textColumnBuilders: [String: TextColumnBuilder] = [
        "trackNumber": { track, showsNumbers, _, digitFont in
            let text = showsNumbers ? track.trackNumber.map(String.init) ?? "" : ""
            return TextColumnSpec(text: text, font: digitFont, color: .secondaryLabelColor, alignment: .right)
        },
        "discNumber": { track, _, _, digitFont in
            TextColumnSpec(
                text: track.discNumber.map(String.init) ?? "",
                font: digitFont,
                color: .secondaryLabelColor,
                alignment: .left
            )
        },
        "genre": { track, _, font, _ in
            TextColumnSpec(text: track.displayGenre, font: font, color: .labelColor, alignment: .left)
        },
        "year": { track, _, font, _ in
            TextColumnSpec(text: track.displayYear, font: font, color: .labelColor, alignment: .left)
        },
        "composer": { track, _, font, _ in
            TextColumnSpec(text: track.displayComposer, font: font, color: .labelColor, alignment: .left)
        },
        "filename": { track, _, font, _ in
            TextColumnSpec(text: track.filename, font: font, color: .secondaryLabelColor, alignment: .left)
        },
        "dateAdded": { track, _, font, _ in
            let text = track.dateAdded.map { TrackTable.Coordinator.dateFormatter.string(from: $0) } ?? ""
            return TextColumnSpec(text: text, font: font, color: .secondaryLabelColor, alignment: .left)
        },
        "duration": { track, _, _, digitFont in
            TextColumnSpec(
                text: HelperUtils.formattedDuration(track.duration),
                font: digitFont,
                color: .secondaryLabelColor,
                alignment: .right
            )
        }
    ]

    private func textColumnSpec(columnID: String, track: Track, font: NSFont, digitFont: NSFont) -> TextColumnSpec? {
        Self.textColumnBuilders[columnID]?(track, parent.showsTrackNumbers, font, digitFont)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = tableView.makeView(withIdentifier: TrackRowView.identifier, owner: nil) as? TrackRowView
            ?? TrackRowView()
        rowView.identifier = TrackRowView.identifier
        (rowView.titleColumn, rowView.textOffset) = separatorInset(in: tableView)
        rowView.moreColumn = moreColumnIndex
        rowView.isLastRow = row == tracks.count - 1
        return rowView
    }

    /// The separator starts where the title's text does: past the artwork
    /// or the play button, as in the Music app.
    private func separatorInset(in tableView: NSTableView) -> (column: Int, offset: CGFloat) {
        let rowSize = parent.layout == .album ? TableRowSize.compact : parent.rowSize
        let column = titleColumnIndex >= 0
            ? titleColumnIndex
            : tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("title"))
        return (column, TrackTitleCellView.textOffset(for: rowSize) + 2)
    }

    /// "Album — Artist" under the title, as in the Music app's song lists,
    /// leaving out what a visible column already shows.
    private func subtitle(for track: Track) -> String? {
        guard parent.layout == .standard, parent.rowSize == .expanded else { return nil }
        let album = showsAlbumColumn ? "" : track.displayAlbum
        let artist = showsArtistColumn ? "" : track.displayArtist
        if album.isEmpty { return artist.isEmpty ? nil : artist }
        if artist.isEmpty { return album }
        return "\(album) — \(artist)"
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

    func tableViewColumnDidMove(_ notification: Notification) {
        guard let table else { return }
        refreshColumnMetadata(in: table)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table else { return }
        let titleIndex = titleColumnIndex >= 0
            ? titleColumnIndex
            : table.tableColumns.firstIndex { $0.identifier.rawValue == "title" } ?? -1
        if titleIndex >= 0 {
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
