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

/// Artwork with a play/pause overlay on the current or selected row, then the
/// title over the "Album — Artist" line.
final class TrackTitleCellView: NSTableCellView {
    private static let titleFont = NSFont.systemFont(ofSize: 13)
    private static let singleLineHeight: CGFloat = {
        let probe = NSTextField(labelWithString: "Ag")
        probe.font = titleFont
        return ceil(probe.intrinsicContentSize.height)
    }()

    private let artwork = NSImageView()
    private let placeholder = NSImageView()
    private let dimmer = NSView()
    private let playButton = NSButton()
    /// Instantiated lazily: at most one row in the table is playing at a time.
    private var equalizer: NowPlayingBarsView?
    private let label = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var rowSize: TableRowSize = .expanded
    private var trackKey: String?
    private var artworkTask: Task<Void, Never>?
    private var action: (() -> Void)?
    private var hasLaidOut = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureSubviews()
        [artwork, placeholder, dimmer, playButton, label, subtitleLabel].forEach(addSubview)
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
        label.font = Self.titleFont
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = Self.titleFont
        subtitleLabel.textColor = .secondaryLabelColor
    }

    func configure(_ config: TrackTitleCellConfiguration) {
        let rowSizeChanged = rowSize != config.rowSize
        self.rowSize = config.rowSize
        self.action = config.action
        if label.stringValue != config.track.title {
            label.stringValue = config.track.title
        }
        let subtitle = config.subtitle ?? ""
        let subtitleHidden = config.subtitle == nil
        let subtitleChanged = subtitleLabel.isHidden != subtitleHidden
        if subtitleLabel.stringValue != subtitle {
            subtitleLabel.stringValue = subtitle
        }
        subtitleLabel.isHidden = subtitleHidden

        let expanded = config.rowSize == .expanded
        applyPlaybackControls(config: config, expanded: expanded)
        if expanded {
            loadArtwork(for: config.track, database: config.database)
        } else {
            placeholder.isHidden = true
            artworkTask?.cancel()
        }
        if !hasLaidOut || rowSizeChanged || subtitleChanged {
            needsLayout = true
        }
    }

    private func applyPlaybackControls(config: TrackTitleCellConfiguration, expanded: Bool) {
        let showsButton = config.isCurrent || config.isSelected
        artwork.isHidden = !expanded
        playButton.isHidden = !showsButton
        let showsEqualizer = expanded && config.isCurrent && config.isPlaying && !config.isSelected
        if showsEqualizer {
            let bars = ensureEqualizer()
            bars.isHidden = false
            bars.isAnimating = true
        } else if let equalizer {
            equalizer.isHidden = true
            equalizer.isAnimating = false
        }
        dimmer.isHidden = !(expanded && showsButton)
        if showsButton {
            let symbol = config.isCurrent && config.isPlaying ? Icons.pauseFill : Icons.playFill
            playButton.image = showsEqualizer ? nil : .symbol(symbol, size: expanded ? 20 : 14)
            playButton.contentTintColor = expanded ? .white : .labelColor
        } else if playButton.image != nil {
            playButton.image = nil
        }
    }

    private func loadArtwork(for track: Track, database: DatabaseManager) {
        let key = TrackArtworkCache.shared.cacheKeyString(for: track)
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
        artworkTask = Task { [weak self] in
            let image = await TrackArtworkCache.shared.loadImage(for: track) {
                TrackArtworkCache.loadListArtworkData(for: track, database: database)
            }
            guard !Task.isCancelled, let self, self.trackKey == key else { return }
            self.setArtwork(image)
        }
    }

    private func ensureEqualizer() -> NowPlayingBarsView {
        if let equalizer { return equalizer }
        let bars = NowPlayingBarsView()
        let size = ViewDefaults.listArtworkSize
        bars.frame = NSRect(x: 0, y: bounds.midY - size / 2, width: size, height: size)
        addSubview(bars, positioned: .below, relativeTo: playButton)
        equalizer = bars
        return bars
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
        hasLaidOut = true
        let midY = bounds.midY
        if rowSize == .expanded {
            let size = ViewDefaults.listArtworkSize
            let box = NSRect(x: 0, y: midY - size / 2, width: size, height: size)
            [artwork, dimmer, placeholder, playButton].forEach { $0.frame = box }
            equalizer?.frame = box
        } else {
            playButton.frame = NSRect(x: 0, y: midY - 10, width: 20, height: 20)
        }
        let xOffset = Self.textOffset(for: rowSize)
        layoutTitleLabels(xOffset: xOffset, width: max(0, bounds.width - xOffset - 2), midY: midY)
    }

    private func layoutTitleLabels(xOffset: CGFloat, width: CGFloat, midY: CGFloat) {
        let height = Self.singleLineHeight
        if subtitleLabel.isHidden {
            label.frame = NSRect(x: xOffset, y: midY - height / 2, width: width, height: height)
        } else {
            let top = midY + height
            label.frame = NSRect(x: xOffset, y: top - height, width: width, height: height)
            subtitleLabel.frame = NSRect(x: xOffset, y: top - height * 2, width: width, height: height)
        }
    }

    @objc
    private func tapped() { action?() }
}
