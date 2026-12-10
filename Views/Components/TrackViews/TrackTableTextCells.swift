#if os(macOS)
import AppKit

class TextCellView: NSTableCellView {
    private static let singleLineHeight: CGFloat = {
        let probe = NSTextField(labelWithString: "Ag")
        probe.font = NSFont.systemFont(ofSize: 13)
        return ceil(probe.intrinsicContentSize.height)
    }()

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
        let height = Self.singleLineHeight
        label.frame = NSRect(x: 2, y: (bounds.height - height) / 2, width: bounds.width - 4, height: height)
    }
}

/// Artist and album names: underlined with a pointing hand on hover, as in Apple Music.
final class LinkCellView: TextCellView {
    private var action: (() -> Void)?
    private var text = ""
    private var font = NSFont.systemFont(ofSize: 13)
    private var isHovered = false {
        didSet { if oldValue != isHovered { render() } }
    }
    private var hasTrackingArea = false
    private var cachedTextWidth: CGFloat?

    func configure(text: String, font: NSFont, action: @escaping () -> Void) {
        self.action = action
        let unchanged = self.text == text && self.font == font && !isHovered
        if unchanged { return }
        self.text = text
        self.font = font
        cachedTextWidth = nil
        isHovered = false
        render()
        needsLayout = true
    }

    private func render() {
        if isHovered {
            label.attributedStringValue = NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ]
            )
        } else {
            label.font = font
            label.textColor = .labelColor
            label.stringValue = text
        }
    }

    private var textRect: NSRect {
        let measured = cachedTextWidth ?? {
            let width = label.intrinsicContentSize.width
            cachedTextWidth = width
            return width
        }()
        let width = min(measured + 4, label.frame.width)
        return NSRect(x: label.frame.minX, y: label.frame.minY, width: width, height: label.frame.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !hasTrackingArea else { return }
        hasTrackingArea = true
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func cursorUpdate(with event: NSEvent) {
        (isOverText(event) ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = isOverText(event)
        if isHovered { NSCursor.pointingHand.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let over = isOverText(event)
        guard over != isHovered else { return }
        isHovered = over
        (over ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
    }

    func isOverText(_ event: NSEvent) -> Bool {
        textRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        if isOverText(event) { action?() } else { super.mouseDown(with: event) }
    }
}
#endif
