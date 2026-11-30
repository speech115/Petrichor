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
