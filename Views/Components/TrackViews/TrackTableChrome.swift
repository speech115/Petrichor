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

// MARK: - Header above the rows

/// The column header with its rows. On its own the header sits above the
/// scrolling rows. Given a page header (a playlist's cover, title and
/// buttons) the whole page scrolls, as in the Music app: the page header rides
/// up with the rows, and the column header follows it, then stays pinned in
/// the toolbar's band while the rows pass under it.
final class TrackTableContainer: NSView {
    private let header: NSTableHeaderView?
    let scrollView: NSScrollView
    private var pageHost: PageHeaderHostingView?
    /// The toolbar band's soft edge, as macOS draws over scrolled content: a
    /// blur of what passes under the pinned column header, fading out below it.
    private let edgeEffect = ScrollEdgeEffectView()
    private var observers: [NSObjectProtocol] = []

    private static let headerHeight: CGFloat = 28
    private static let bottomInset = PlayerView.reservedHeight

    /// The window's top safe area (toolbar) the page starts below.
    private var topSafeArea: CGFloat = 0

    init(header: NSTableHeaderView?, scrollView: NSScrollView) {
        self.header = header
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(scrollView)
        let center = NotificationCenter.default
        if let header {
            addSubview(header)
            // Detached from the scroll view, the header no longer hears of
            // column changes from it.
            for name in [NSTableView.columnDidResizeNotification, NSTableView.columnDidMoveNotification] {
                observers.append(center.addObserver(forName: name, object: header.tableView, queue: .main) { [weak header] _ in
                    MainActor.assumeIsolated { header?.needsDisplay = true }
                })
            }
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        observers.append(center.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followScroll() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var isFlipped: Bool { true }

    private var headerHeight: CGFloat {
        header == nil ? 0 : Self.headerHeight
    }

    /// Sets or updates the page header and the safe area above it.
    func setPageHeader(_ content: AnyView?, topSafeArea: CGFloat) {
        self.topSafeArea = topSafeArea
        if let content {
            if let pageHost {
                pageHost.rootView = content
            } else {
                let host = PageHeaderHostingView(rootView: content)
                host.scrollTarget = scrollView
                addSubview(host, positioned: .above, relativeTo: scrollView)
                addSubview(edgeEffect, positioned: .above, relativeTo: host)
                pageHost = host
                scrollToTop()
            }
        } else if let pageHost {
            pageHost.removeFromSuperview()
            edgeEffect.removeFromSuperview()
            self.pageHost = nil
        }
        needsLayout = true
    }

    /// How far the page has scrolled: 0 with the page header fully shown.
    private var scrolledDistance: CGFloat {
        scrollView.contentView.bounds.minY + scrollView.contentInsets.top
    }

    /// The page header's height, measured once per layout: the rows' top
    /// inset and the column header's position must come from the same value,
    /// or the rows slide under the column titles.
    private var heroHeight: CGFloat = 0

    func scrollToTop() {
        layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func layout() {
        super.layout()
        let top: CGFloat
        if pageHost != nil {
            scrollView.frame = bounds
            heroHeight = pageHost?.fittingSize.height ?? 0
            top = topSafeArea + heroHeight + headerHeight
        } else {
            scrollView.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: bounds.height - headerHeight)
            top = 0
        }
        if scrollView.contentInsets.top != top {
            let wasAtTop = scrolledDistance <= 0
            scrollView.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: Self.bottomInset, right: 0)
            scrollView.scrollerInsets = NSEdgeInsets(
                top: pageHost == nil ? 0 : topSafeArea,
                left: 0,
                bottom: Self.bottomInset,
                right: 0
            )
            if wasAtTop { scrollToTop() }
        }
        followScroll()
        header?.needsDisplay = true
    }

    private func followScroll() {
        guard let pageHost else {
            header?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
            return
        }
        let distance = max(0, scrolledDistance)
        pageHost.frame = NSRect(x: 0, y: topSafeArea - distance, width: bounds.width, height: heroHeight)
        // Pin directly beneath the window's toolbar band so column titles
        // never collide with toolbar buttons or the search field.
        let stickyTop = topSafeArea
        let headerY = max(stickyTop, topSafeArea + heroHeight - distance)
        header?.frame = NSRect(x: 0, y: headerY, width: bounds.width, height: headerHeight)
        // Only once content reaches the toolbar / pinned header band.
        let bandBottom = stickyTop + (header != nil && headerY <= stickyTop ? headerHeight : 0) + 12
        edgeEffect.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bandBottom)
        edgeEffect.alphaValue = min(1, distance / 24)
    }
}

/// A blur of the window's content behind it that fades out toward its bottom
/// edge, like the soft scroll edge effect macOS draws under a toolbar.
private final class ScrollEdgeEffectView: NSVisualEffectView {
    private let fade = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .windowBackground
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        wantsLayer = true
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, 0.6, 1]
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        fade.frame = bounds
        // Opaque at the top edge, clear at the bottom, whichever way the layer is flipped.
        let flipped = layer?.isGeometryFlipped ?? false
        fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
    }

    /// Purely visual: clicks reach the column header and the rows below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The page header inside the list's container: its wheel events scroll the
/// page, as anywhere else on it.
private final class PageHeaderHostingView: NSHostingView<AnyView> {
    weak var scrollTarget: NSScrollView?

    /// The header grew or shrank (cover loaded, title wrapped): the list
    /// re-measures it and moves its rows and column titles together.
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }

    override func scrollWheel(with event: NSEvent) {
        if let scrollTarget {
            scrollTarget.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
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

// MARK: - Rows

/// Favorite star in the row gutter, as in the Music app: visible only on favorited
/// rows and painted yellow so selection does not wash it out.
final class FavoriteCellView: NSTableCellView {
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
final class MoreCellView: NSTableCellView {
    private let button = NSButton()
    private var action: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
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
final class TrackRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("trackRow")

    /// The title cell's column and its text's offset in the cell.
    var titleColumn = -1
    var textOffset: CGFloat = 0 {
        didSet { if oldValue != textOffset { needsDisplay = true } }
    }
    var isLastRow = false {
        didSet { if oldValue != isLastRow { needsDisplay = true } }
    }

    /// Measured from the title cell itself: the table style insets cells
    /// inside their columns by its own padding.
    private var separatorInset: CGFloat {
        guard titleColumn >= 0, let cell = view(atColumn: titleColumn) as? NSView else { return 0 }
        return cell.frame.minX + textOffset
    }

    /// Ends right past the "…" button (or the last visible cell).
    private var separatorEnd: CGFloat {
        if let tableView = superview as? NSTableView {
            let moreColumn = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("more"))
            if moreColumn >= 0, let cell = view(atColumn: moreColumn) as? NSView {
                return min(bounds.width, cell.frame.minX + 28)
            }
        }
        return bounds.width - 28
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    /// AppKit's override point for the grid's horizontal line: the same line
    /// in the table's grid color, from the title's text to the row's end.
    override func drawSeparator(in dirtyRect: NSRect) {
        // The selection's own fill marks the row; a line through it or after the last row would not.
        guard !isSelected, !isLastRow else { return }
        let gridColor = (superview as? NSTableView)?.gridColor ?? .separatorColor
        gridColor.setFill()
        let height = 1 / (window?.backingScaleFactor ?? 2)
        let start = separatorInset
        let end = separatorEnd
        NSRect(x: start, y: bounds.maxY - height, width: max(0, end - start), height: height).fill()
    }
}
