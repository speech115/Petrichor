import AppKit

/// Favorite star in the row gutter, as in the Music app: visible only on favorited
/// rows and painted yellow so selection does not wash it out.
final class FavoriteCellView: NSTableCellView {
    private let button = NSButton()
    private var action: (() -> Void)?

    private static let removeFavoriteLabel = String(localized: "Remove from Favorites")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = Self.star
        button.setAccessibilityLabel(Self.removeFavoriteLabel)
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
    private static let ellipsisImage: NSImage? = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    private static let moreLabel = String(localized: "More")

    private let button = NSButton()
    private var action: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = Self.ellipsisImage
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(tapped)
        button.setAccessibilityLabel(Self.moreLabel)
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
    var moreColumn = -1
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
        moreCell.map { min(bounds.width, $0.frame.minX + 36) } ?? bounds.width - 28
    }

    private var moreCell: NSView? {
        if moreColumn >= 0 {
            return view(atColumn: moreColumn) as? NSView
        }
        guard let tableView = superview as? NSTableView else { return nil }
        let index = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("more"))
        return index >= 0 ? view(atColumn: index) as? NSView : nil
    }

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }

    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            (moreCell as? MoreCellView)?.isRowHovered = isHovered
        }
    }

    private var hasTrackingArea = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !hasTrackingArea else { return }
        hasTrackingArea = true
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
