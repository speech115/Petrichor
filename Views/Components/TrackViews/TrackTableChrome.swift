import AppKit
import SwiftUI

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

// MARK: - Unified Scroll View (Page Header + Column Header + Rows)

/// The song list's `NSScrollView`: `pageHeader` (cover, title, buttons), the
/// column header ("Song / Time"), and the `NSTableView` stack top-to-bottom
/// inside a single flipped `documentView` while `NSScrollView` keeps AppKit's
/// default `NSClipView` and `automaticallyAdjustsContentInsets = true`. That
/// lets macOS 26+'s native top scroll-edge blur (`NSScrollPocket`) activate
/// over the entire page (hero, column titles, and rows) as it scrolls under
/// the toolbar, matching Apple Music.
final class TrackScrollView: NSScrollView {
    /// A new page stays pinned to its top until the window's toolbar inset is known.
    private enum ScrollPhase {
        case pinningToTop
        case settled
    }

    private let documentContainer = TrackDocumentView()
    private let table: NSTableView
    private let header: NSTableHeaderView?
    private var pageHost: PageHeaderHostingView?
    private var footerHost: PageHeaderHostingView?
    private var observers: [NSObjectProtocol] = []
    private var scrollPhase = ScrollPhase.pinningToTop

    /// The Music app's column titles are 32 pt tall.
    private static let headerHeight: CGFloat = 32
    private static let bottomInset = PlayerView.reservedHeight

    init(header: NSTableHeaderView?, table: NSTableView) {
        self.table = table
        self.header = header
        super.init(frame: .zero)
        borderType = .noBorder
        drawsBackground = false
        contentView.drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = true

        documentContainer.addSubview(table)
        documentView = documentContainer

        let center = NotificationCenter.default
        table.postsFrameChangedNotifications = true
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: table, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        })
        if let header {
            documentContainer.addSubview(header)
            // Detached from table.headerView, so keep it redrawn on column moves/resizes.
            for name in [NSTableView.columnDidResizeNotification, NSTableView.columnDidMoveNotification] {
                observers.append(center.addObserver(forName: name, object: table, queue: .main) { [weak header] _ in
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

    private var headerHeight: CGFloat {
        header == nil ? 0 : Self.headerHeight
    }

    /// Sets or updates the page header above the column header and rows.
    func setPageHeader(_ content: AnyView?) {
        if pageHost == nil, content != nil {
            scrollPhase = .pinningToTop
        }
        pageHost = host(content, replacing: pageHost)
        if pageHost != nil {
            needsLayout = true
        }
    }

    /// Sets or updates the text under the last row.
    func setPageFooter(_ content: AnyView?) {
        let hadFooter = footerHost != nil
        footerHost = host(content, replacing: footerHost)
        if hadFooter || footerHost != nil {
            needsLayout = true
        }
    }

    /// Updates the current host's content, adds a host for new content, or removes it when there is none.
    private func host(_ content: AnyView?, replacing current: PageHeaderHostingView?) -> PageHeaderHostingView? {
        guard let content else {
            current?.removeFromSuperview()
            return nil
        }
        if let current {
            current.rootView = content
            return current
        }
        let host = PageHeaderHostingView(rootView: content)
        documentContainer.addSubview(host)
        return host
    }

    func scrollToTop() {
        layoutSubtreeIfNeeded()
        contentView.scroll(to: NSPoint(x: 0, y: -contentView.contentInsets.top))
        reflectScrolledClipView(contentView)
        scrollPhase = .settled
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            needsLayout = true
        }
    }

    override func layout() {
        let wasAtTop = scrollPhase == .pinningToTop || contentView.bounds.minY <= -contentView.contentInsets.top + 1

        super.layout()

        let width = contentView.bounds.width
        let heroHeight = fittingHeight(of: pageHost, width: width)
        let rows = table.numberOfRows
        let tableHeight = rows > 0 ? table.rect(ofRow: rows - 1).maxY : 0
        let footerHeight = fittingHeight(of: footerHost, width: width)
        let totalHeight = max(
            contentView.bounds.height - contentView.contentInsets.top,
            heroHeight + headerHeight + tableHeight + footerHeight + Self.bottomInset
        )

        let sizeChanged = documentContainer.frame.size != NSSize(width: width, height: totalHeight)
        documentContainer.frame = NSRect(x: 0, y: 0, width: width, height: totalHeight)
        pageHost?.frame = NSRect(x: 0, y: 0, width: width, height: heroHeight)
        header?.frame = NSRect(x: 0, y: heroHeight, width: width, height: headerHeight)
        let targetTableFrame = NSRect(x: 0, y: heroHeight + headerHeight, width: width, height: tableHeight)
        if table.frame != targetTableFrame {
            table.frame = targetTableFrame
        }
        footerHost?.frame = NSRect(x: 0, y: heroHeight + headerHeight + tableHeight, width: width, height: footerHeight)
        header?.needsDisplay = true

        if sizeChanged || scrollPhase == .pinningToTop {
            keepTop(wasAtTop: wasAtTop)
        }
    }

    /// Measured at the current column width so wrapped titles compute accurately.
    private func fittingHeight(of host: PageHeaderHostingView?, width: CGFloat) -> CGFloat {
        guard let host else { return 0 }
        host.frame.size.width = width
        return host.fittingSize.height
    }

    /// A page at its top stays there as its size changes; the pin on a new
    /// page ends once the window's toolbar inset is known.
    private func keepTop(wasAtTop: Bool) {
        if wasAtTop {
            contentView.scroll(to: NSPoint(x: 0, y: -contentView.contentInsets.top))
        }
        reflectScrolledClipView(contentView)
        if window != nil && contentView.contentInsets.top > 0 {
            scrollPhase = .settled
        }
    }
}

private final class TrackDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Hosts the SwiftUI page header inside `TrackScrollView.contentView` and triggers
/// re-layout whenever its height changes (artwork load, title wrap).
private final class PageHeaderHostingView: NSHostingView<AnyView> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        enclosingScrollView?.needsLayout = true
    }
}

/// AppKit's header view drawing only its cells and native sort indicators:
/// no bar behind the titles, as the Music app's list.
final class TrackHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        let primarySort = tableView.sortDescriptors.first
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            column.headerCell.draw(withFrame: rect, in: self)
            if let primarySort,
               let key = primarySort.key,
               column.sortDescriptorPrototype?.key == key {
                column.headerCell.drawSortIndicator(
                    withFrame: rect,
                    in: self,
                    ascending: primarySort.ascending,
                    priority: 0
                )
            }
        }
    }
}
