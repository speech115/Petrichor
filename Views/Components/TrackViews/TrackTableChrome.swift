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
    private let documentContainer = TrackDocumentView()
    private let table: NSTableView
    private let header: NSTableHeaderView?
    private var pageHost: PageHeaderHostingView?
    private var footerHost: PageHeaderHostingView?
    private var observers: [NSObjectProtocol] = []
    private var needsInitialScrollToTop = true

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
    func setPageHeader(_ content: AnyView?, topSafeArea: CGFloat) {
        _ = topSafeArea
        if let content {
            if let pageHost {
                pageHost.rootView = content
            } else {
                let host = PageHeaderHostingView(rootView: content)
                documentContainer.addSubview(host)
                pageHost = host
                needsInitialScrollToTop = true
                needsLayout = true
                return
            }
        } else if let pageHost {
            pageHost.removeFromSuperview()
            self.pageHost = nil
        }
        if pageHost != nil {
            needsLayout = true
        }
    }

    /// Sets or updates the text under the last row.
    func setPageFooter(_ content: AnyView?) {
        if let content {
            if let footerHost {
                footerHost.rootView = content
            } else {
                let host = PageHeaderHostingView(rootView: content)
                documentContainer.addSubview(host)
                footerHost = host
            }
        } else {
            footerHost?.removeFromSuperview()
            footerHost = nil
        }
        needsLayout = true
    }

    func scrollToTop() {
        layoutSubtreeIfNeeded()
        contentView.scroll(to: NSPoint(x: 0, y: -contentView.contentInsets.top))
        reflectScrolledClipView(contentView)
        needsInitialScrollToTop = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            needsLayout = true
        }
    }

    override func layout() {
        let wasAtTop = needsInitialScrollToTop || contentView.bounds.minY <= -contentView.contentInsets.top + 1

        super.layout()

        let width = contentView.bounds.width
        let heroHeight: CGFloat
        if let pageHost {
            // Measure at the current column width so wrapped titles compute accurately.
            pageHost.frame.size.width = width
            heroHeight = pageHost.fittingSize.height
        } else {
            heroHeight = 0
        }

        let rows = table.numberOfRows
        let tableHeight = rows > 0 ? table.rect(ofRow: rows - 1).maxY : 0
        let footerHeight: CGFloat
        if let footerHost {
            footerHost.frame.size.width = width
            footerHeight = footerHost.fittingSize.height
        } else {
            footerHeight = 0
        }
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

        if sizeChanged || needsInitialScrollToTop {
            if wasAtTop {
                contentView.scroll(to: NSPoint(x: 0, y: -contentView.contentInsets.top))
            }
            reflectScrolledClipView(contentView)
            if window != nil && contentView.contentInsets.top > 0 {
                needsInitialScrollToTop = false
            }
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
        // 20 pt from the star's center to the artwork and a 28 pt wide hit
        // area, as in the Music app.
        button.frame = NSRect(x: bounds.maxX - 31, y: bounds.minY, width: 28, height: bounds.height)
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
        button.contentTintColor = .secondaryLabelColor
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

    /// Dim at rest and full strength while the pointer is over its row, as
    /// the Music app's "…".
    var isRowHovered = false {
        didSet { button.contentTintColor = isRowHovered ? .labelColor : .secondaryLabelColor }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isRowHovered = false
    }

    override func layout() {
        super.layout()
        button.frame = NSRect(x: 3.5, y: bounds.minY, width: 24, height: bounds.height)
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
                return min(bounds.width, cell.frame.minX + 36)
            }
        }
        return bounds.width - 28
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    private var isHovered = false {
        didSet {
            guard oldValue != isHovered, let tableView = superview as? NSTableView else { return }
            let moreColumn = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("more"))
            guard moreColumn >= 0 else { return }
            (view(atColumn: moreColumn) as? MoreCellView)?.isRowHovered = isHovered
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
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

/// The Music app's "now playing" mark: four white bars, 3 pt wide on a 4 pt
/// pitch, standing on a shared baseline in a 16 pt box centered over the
/// cover and bouncing each to its own rhythm.
final class NowPlayingBarsView: NSView {
    private static let barWidth: CGFloat = 3
    private static let pitch: CGFloat = 4
    private static let boxHeight: CGFloat = 16
    private static let minHeight: CGFloat = 4
    /// Each bar's heights (as fractions of the box) and loop length, so the
    /// four never move in step.
    /// About 0.65 s per height, as calm as the Music app's bars.
    private static let rhythms: [(heights: [CGFloat], duration: CFTimeInterval)] = [
        ([0.40, 0.85, 0.55, 1.00, 0.35, 0.70, 0.45, 0.90], 4.9),
        ([0.75, 0.45, 1.00, 0.60, 0.90, 0.40, 0.80, 0.55], 5.8),
        ([0.95, 0.60, 0.80, 0.40, 1.00, 0.70, 0.50, 0.85], 4.4),
        ([0.55, 1.00, 0.45, 0.80, 0.60, 0.95, 0.35, 0.70], 5.3)
    ]

    private let bars: [CALayer]

    var isAnimating = false {
        didSet {
            guard oldValue != isAnimating else { return }
            if isAnimating {
                startAnimating()
            } else {
                stopAnimating()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        bars = Self.rhythms.map { _ in
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = Self.barWidth / 2
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            return bar
        }
        super.init(frame: frameRect)
        // Hosts its own layer: a backing layer AppKit makes later would not
        // carry the bars added here.
        let host = CALayer()
        layer = host
        wantsLayer = true
        bars.forEach { host.addSublayer($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutBars()
    }

    override func layout() {
        super.layout()
        layoutBars()
    }

    private func layoutBars() {
        let width = Self.pitch * CGFloat(bars.count - 1) + Self.barWidth
        let left = (bounds.width - width) / 2
        let baseline = (bounds.height - Self.boxHeight) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let height = Self.boxHeight * Self.rhythms[index].heights[0]
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: height)
            bar.position = CGPoint(x: left + Self.pitch * CGFloat(index) + Self.barWidth / 2, y: baseline)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A reused cell coming back on screen picks its animation up again.
        if window != nil, isAnimating { startAnimating() }
    }

    private func startAnimating() {
        for (index, bar) in bars.enumerated() {
            let rhythm = Self.rhythms[index]
            let heights = rhythm.heights + [rhythm.heights[0]]
            let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = heights.map { max(Self.minHeight, Self.boxHeight * $0) }
            animation.duration = rhythm.duration
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.calculationMode = .cubic
            animation.isRemovedOnCompletion = false
            bar.add(animation, forKey: "bounce")
        }
    }

    private func stopAnimating() {
        bars.forEach { $0.removeAnimation(forKey: "bounce") }
    }
}
