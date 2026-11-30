import AppKit

/// A song list's column title as the Music app sets it: secondary semibold
/// text with no bezel and no dividers, except a thin one before Time. The
/// header view around it stays AppKit's own, so its background and its look
/// while rows scroll under it are the system's.
final class TrackHeaderCell: NSTableHeaderCell {
    /// Draws the thin line before the column, as the Music app does before Time.
    var drawsLeadingDivider = false

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
        if drawsLeadingDivider {
            NSColor.separatorColor.setFill()
            NSRect(x: cellFrame.minX, y: cellFrame.minY + 6, width: 1, height: cellFrame.height - 12).fill()
        }
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ])
        let inset = cellFrame.insetBy(dx: 4, dy: 0)
        let height = title.size().height
        title.draw(in: NSRect(x: inset.minX, y: inset.midY - height / 2, width: inset.width, height: height))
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
final class TrackHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            column.headerCell.draw(withFrame: rect, in: self)
        }
    }
}
