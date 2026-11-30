import AppKit

/// The Music app's list header: the column titles in secondary text with no
/// rule under them, and one divider, before Time. It stays pinned while the
/// rows scroll, so it is painted in the page color: rows must not show
/// through the titles.
final class TrackHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        let sortKey = tableView.sortDescriptors.first
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            let cell = column.headerCell
            cell.attributedStringValue = NSAttributedString(string: column.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: Self.paragraph(cell.alignment),
            ])
            cell.drawInterior(withFrame: rect, in: self)
            if let sortKey, let prototype = column.sortDescriptorPrototype, prototype.key == sortKey.key {
                cell.drawSortIndicator(withFrame: rect, in: self, ascending: sortKey.ascending, priority: 0)
            }
            if column.identifier.rawValue == "duration" {
                NSColor.separatorColor.setFill()
                NSRect(x: rect.minX, y: rect.minY + 6, width: 1, height: rect.height - 12).fill()
            }
        }
    }

    private static func paragraph(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return style
    }
}
