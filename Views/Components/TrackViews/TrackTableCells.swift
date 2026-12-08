import AppKit

struct TrackTitleCellConfiguration {
    let track: Track
    let rowSize: TableRowSize
    let isCurrent: Bool
    let isPlaying: Bool
    let isSelected: Bool
    let subtitle: String?
    let database: DatabaseManager
    let action: () -> Void
}

class TextCellView: NSTableCellView {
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
        let height = label.intrinsicContentSize.height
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
    private var trackingArea: NSTrackingArea?
    private var textWidth: CGFloat = 0

    func configure(text: String, font: NSFont, action: @escaping () -> Void) {
        self.text = text
        self.font = font
        self.action = action
        textWidth = NSAttributedString(string: text, attributes: [.font: font]).size().width
        isHovered = false
        render()
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    private func render() {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if isHovered { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
    }

    private var textRect: NSRect {
        let width = min(textWidth + 4, label.frame.width)
        return NSRect(x: label.frame.minX, y: label.frame.minY, width: width, height: label.frame.height)
    }

    override func layout() {
        super.layout()
        updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: textRect, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() { addCursorRect(textRect, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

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

/// Artwork with a play/pause overlay on the current or selected row, then the
/// title over the "Album — Artist" line.
final class TrackTitleCellView: NSTableCellView {
    private let artwork = NSImageView()
    private let placeholder = NSImageView()
    private let dimmer = NSView()
    private let playButton = NSButton()
    private let equalizer = NowPlayingBarsView()
    private let label = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var rowSize: TableRowSize = .expanded
    private var trackKey: String?
    private var artworkTask: Task<Void, Never>?
    private var action: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureSubviews()
        [artwork, placeholder, dimmer, equalizer, playButton, label, subtitleLabel].forEach(addSubview)
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureSubviews() {
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.wantsLayer = true
        artwork.layer?.cornerRadius = 4
        artwork.layer?.masksToBounds = true
        artwork.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.2).cgColor
        placeholder.image = .symbol(Icons.musicNote, size: 18)
        placeholder.contentTintColor = .secondaryLabelColor
        dimmer.wantsLayer = true
        dimmer.layer?.cornerRadius = 4
        dimmer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        playButton.isBordered = false
        playButton.imagePosition = .imageOnly
        playButton.target = self
        playButton.action = #selector(tapped)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = .secondaryLabelColor
    }

    func configure(_ config: TrackTitleCellConfiguration) {
        self.rowSize = config.rowSize
        self.action = config.action
        label.stringValue = config.track.title
        label.font = .systemFont(ofSize: 13)
        subtitleLabel.stringValue = config.subtitle ?? ""
        subtitleLabel.isHidden = config.subtitle == nil

        let expanded = config.rowSize == .expanded
        let showsButton = config.isCurrent || config.isSelected
        artwork.isHidden = !expanded
        playButton.isHidden = !showsButton
        let showsEqualizer = expanded && config.isCurrent && config.isPlaying && !config.isSelected
        equalizer.isHidden = !showsEqualizer
        equalizer.isAnimating = showsEqualizer
        dimmer.isHidden = !(expanded && showsButton)
        let symbol = config.isCurrent && config.isPlaying ? Icons.pauseFill : Icons.playFill
        playButton.image = showsEqualizer ? nil : .symbol(symbol, size: expanded ? 20 : 14)
        playButton.contentTintColor = expanded ? .white : .labelColor

        if expanded {
            loadArtwork(for: config.track, database: config.database)
        } else {
            placeholder.isHidden = true
            artworkTask?.cancel()
        }
        needsLayout = true
    }

    private func loadArtwork(for track: Track, database: DatabaseManager) {
        let key = track.id
        let changed = key != trackKey
        trackKey = key
        if let cached = TrackArtworkCache.shared.getCachedImage(for: track) {
            artworkTask?.cancel()
            setArtwork(cached)
            return
        }
        guard changed || artwork.image == nil else { return }
        artworkTask?.cancel()
        setArtwork(nil)
        let albumId = track.albumId
        let trackId = track.trackId
        artworkTask = Task { [weak self] in
            let image = await TrackArtworkCache.shared.loadImage(for: track) {
                database.getArtworkData(albumId: albumId, trackId: trackId)
            }
            guard !Task.isCancelled, let self, self.trackKey == key else { return }
            self.setArtwork(image)
        }
    }

    private func setArtwork(_ image: PlatformImage?) {
        artwork.image = image
        placeholder.isHidden = image != nil || rowSize != .expanded
    }

    /// Where the title's text starts in the cell, for the row's separator.
    static func textOffset(for rowSize: TableRowSize) -> CGFloat {
        rowSize == .expanded ? ViewDefaults.listArtworkSize + 10 : 20 + 8
    }

    override func layout() {
        super.layout()
        let midY = bounds.midY
        if rowSize == .expanded {
            let size = ViewDefaults.listArtworkSize
            let box = NSRect(x: 0, y: midY - size / 2, width: size, height: size)
            [artwork, dimmer, placeholder, equalizer, playButton].forEach { $0.frame = box }
        } else {
            playButton.frame = NSRect(x: 0, y: midY - 10, width: 20, height: 20)
        }
        let xOffset = Self.textOffset(for: rowSize)
        layoutTitleLabels(xOffset: xOffset, width: max(0, bounds.width - xOffset - 2), midY: midY)
    }

    private func layoutTitleLabels(xOffset: CGFloat, width: CGFloat, midY: CGFloat) {
        let height = label.intrinsicContentSize.height
        if subtitleLabel.isHidden {
            label.frame = NSRect(x: xOffset, y: midY - height / 2, width: width, height: height)
        } else {
            let subtitleHeight = subtitleLabel.intrinsicContentSize.height
            let top = midY + (height + subtitleHeight) / 2
            label.frame = NSRect(x: xOffset, y: top - height, width: width, height: height)
            subtitleLabel.frame = NSRect(x: xOffset, y: top - height - subtitleHeight, width: width, height: subtitleHeight)
        }
    }

    @objc
    private func tapped() { action?() }
}
