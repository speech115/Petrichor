import AppKit
import SwiftUI

extension MiniPlayerView {
    // MARK: - Window Move

    /// Moves the window by dragging the artwork / panel header. Uses screen-space
    /// mouse deltas (stable as the window moves) so it doesn't rely on
    /// `isMovableByWindowBackground`, which would otherwise fight queue reordering.
    var windowMoveGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                guard let window = miniWindow else { return }
                if dragStartOrigin == nil {
                    dragStartOrigin = window.frame.origin
                    dragStartMouse = NSEvent.mouseLocation
                }
                guard let startOrigin = dragStartOrigin, let startMouse = dragStartMouse else { return }
                let current = NSEvent.mouseLocation
                window.setFrameOrigin(NSPoint(
                    x: startOrigin.x + (current.x - startMouse.x),
                    y: startOrigin.y + (current.y - startMouse.y)
                ))
            }
            .onEnded { _ in
                dragStartOrigin = nil
                dragStartMouse = nil
            }
    }

    // MARK: - Helpers

    func toggle(_ target: MiniPlayerPanel) {
        if panel == target {
            collapsePanel()
        } else {
            panel = target
            applyWindowSizing(animated: true)
        }
    }

    func collapsePanel() {
        guard panel != .none else { return }
        // Shrink the window while the (possibly tinted) panel is still rendered, so
        // its background doesn't briefly flash to the window color, then drop the
        // panel once the resize finishes. The small buffer guards against removing it
        // a frame before the animation lands.
        let collapsing = panel
        let duration = applyWindowSizing(animated: true, expanded: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) {
            // Skip if a different panel was opened during the collapse animation.
            if panel == collapsing { panel = .none }
        }
    }

    func refreshArtwork() {
        // The held cover, not `currentTrack`'s: a new track arrives without
        // artwork, and drawing that blanked the slot until it loaded.
        let shown = playbackManager.nowPlayingArtwork.shown
        let artCount = NowPlayingArtwork.artworkByteCount(for: shown)
        guard shown?.trackID != currentTrackId || artCount != cachedArtworkByteCount else { return }

        currentTrackId = shown?.trackID
        cachedArtworkByteCount = artCount
        cachedArtwork = NowPlayingArtwork.image(for: shown)
    }

    func applyWindowLevel() {
        miniWindow?.level = miniPlayerAlwaysOnTop ? .floating : .normal
    }

    /// Rounds the hosting content view's layer to match the SwiftUI corner clip.
    /// Without this the opaque NSHostingView's square corners show through as a
    /// sliver behind the rounded clip.
    func roundWindowCorners(_ window: NSWindow) {
        guard let contentView = window.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.cornerRadius = cornerRadius
        contentView.layer?.cornerCurve = .continuous
        contentView.layer?.masksToBounds = true
    }

    func updateGradientColors() {
        gradientColors = NowPlayingArtwork.gradient(
            for: playbackManager.currentTrack,
            isDark: colorScheme == .dark,
            enabled: backgroundUsesArtwork
        )
    }

    // MARK: - Window Sizing

    /// Applies the aspect ratio / min / max for the current panel state and
    /// resizes to fit, keeping the artwork square and pinning the top-left corner
    /// so growth happens downward. The target frame is computed synchronously so
    /// the (resize) animation duration can be returned to the caller; the window
    /// is mutated async so this never runs during a SwiftUI layout pass.
    /// - Returns: the resize animation duration (0 when not animated).
    @discardableResult
    func applyWindowSizing(animated: Bool, expanded: Bool? = nil) -> TimeInterval {
        guard let window = miniWindow else { return 0 }

        let isExpanded = expanded ?? (panel != .none)
        let ratioH = isExpanded ? (1 + panelRatio) : 1
        let width = min(max(window.contentLayoutRect.width, minSide), maxSide)
        let contentSize = NSSize(width: width, height: width * ratioH)
        let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size

        var origin = window.frame.origin
        origin.y = window.frame.maxY - frameSize.height
        let frame = NSRect(origin: origin, size: frameSize)
        let duration = animated ? window.animationResizeTime(frame) : 0

        DispatchQueue.main.async {
            window.contentAspectRatio = NSSize(width: 1, height: ratioH)
            window.contentMinSize = NSSize(width: minSide, height: minSide * ratioH)
            window.contentMaxSize = NSSize(width: maxSide, height: maxSide * ratioH)
            window.setFrame(frame, display: true, animate: animated)
        }

        return duration
    }
}
