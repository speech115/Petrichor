import AppKit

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
    private var occlusionObserver: NSObjectProtocol?
    private var animationsRunning = false

    /// Bars move calmly (~0.65 s per beat), so 24 fps stays smooth while avoiding
    /// 120 Hz ProMotion render-server wakeups.
    private static let frameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 24)

    var isAnimating = false {
        didSet {
            guard oldValue != isAnimating else { return }
            syncAnimationState()
        }
    }

    private var shouldRunAnimations: Bool {
        guard isAnimating, let window else { return false }
        return window.occlusionState.contains(.visible)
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

    deinit {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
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
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncAnimationState() }
            }
        }
        syncAnimationState()
    }

    func syncAnimationState() {
        let active = shouldRunAnimations
        guard active != animationsRunning else { return }
        animationsRunning = active
        if active {
            startAnimating()
        } else {
            stopAnimating()
        }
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
            animation.preferredFrameRateRange = Self.frameRateRange
            animation.isRemovedOnCompletion = false
            bar.add(animation, forKey: "bounce")
        }
    }

    private func stopAnimating() {
        bars.forEach { $0.removeAnimation(forKey: "bounce") }
    }
}
