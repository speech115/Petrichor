import PetrichorCore
import SwiftUI

struct LyricsLoadingView: View {
    let reduceMotion: Bool

    var body: some View {
        Group {
            if reduceMotion {
                placeholders.opacity(0.5)
            } else {
                placeholders
                    .phaseAnimator(
                        [0.3, 0.7],
                        content: { view, opacity in view.opacity(opacity) },
                        animation: { _ in .easeInOut(duration: 0.85) }
                    )
            }
        }
        .accessibilityLabel(String(localized: "Loading lyrics"))
    }

    private var placeholders: some View {
        VStack(spacing: 12) {
            ForEach([170.0, 130.0, 190.0, 110.0], id: \.self) { width in
                Capsule()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: width, height: 13)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LyricsEmptyView: View {
    let fetchError: NSError?
    @Binding var onlineLyricsEnabled: Bool
    let onRetry: () -> Void

    /// The empty-state glyph follows Dynamic Type; the cap keeps it from
    /// dwarfing the message under it at the largest accessibility sizes.
    @ScaledMetric(relativeTo: .largeTitle)
    private var iconSize: CGFloat = 48

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: Icons.lyricsBubble)
                    .font(.system(size: min(iconSize, 72)))
                    .foregroundColor(.secondary)

                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if !onlineLyricsEnabled {
                    Button(String(localized: "Enable Online Lyrics")) {
                        onlineLyricsEnabled = true
                    }
                } else if fetchError != nil {
                    Button(action: onRetry) {
                        Label(String(localized: "Retry"), systemImage: Icons.arrowClockwise)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private var isOffline: Bool {
        guard let fetchError, fetchError.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorDataNotAllowed,
            NSURLErrorInternationalRoamingOff
        ].contains(fetchError.code)
    }

    private var title: String {
        if !onlineLyricsEnabled { return String(localized: "Online Lyrics Are Off") }
        if isOffline { return String(localized: "No Internet Connection") }
        if fetchError != nil { return String(localized: "Couldn't Load Lyrics") }
        return String(localized: "No Lyrics Available")
    }

    private var description: String {
        if !onlineLyricsEnabled {
            return String(localized: "No lyrics in this file. Enable online search to look for them.")
        }
        if isOffline { return String(localized: "Connect to the internet and try again.") }
        if fetchError != nil { return String(localized: "The lyrics service couldn't be reached. Try again.") }
        return String(localized: "No lyrics were found for this song.")
    }
}

/// The active lyric line, lit from the leading edge as the line is sung: the
/// whole line drawn dimmed, then a lit copy masked up to `progress`, carried
/// across wrapped lines in reading order, with a soft edge like Apple
/// Music's. Lines that are not lit draw plainly.
struct LyricLineFill: TextRenderer, Animatable {
    var progress: Double
    let isLit: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private static let dimOpacity = 0.45
    private static let edgeWidth: CGFloat = 24

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard isLit else {
            for line in layout { context.draw(line) }
            return
        }
        let lines = Array(layout)
        let total = lines.reduce(0) { $0 + $1.typographicBounds.width }
        var remaining = progress * total

        for line in lines {
            var dimmed = context
            dimmed.opacity = Self.dimOpacity
            dimmed.draw(line)

            let bounds = line.typographicBounds.rect.insetBy(dx: 0, dy: -6)
            let lit = min(max(remaining, 0), bounds.width)
            remaining -= bounds.width
            guard lit > 0 else { continue }

            var bright = context
            bright.clipToLayer { mask in
                let solid = CGRect(x: bounds.minX, y: bounds.minY, width: lit, height: bounds.height)
                mask.fill(Path(solid), with: .color(.black))
                let edge = CGRect(x: solid.maxX, y: bounds.minY, width: Self.edgeWidth, height: bounds.height)
                mask.fill(Path(edge), with: .linearGradient(
                    Gradient(colors: [.black, .clear]),
                    startPoint: CGPoint(x: edge.minX, y: edge.midY),
                    endPoint: CGPoint(x: edge.maxX, y: edge.midY)
                ))
            }
            bright.draw(line)
        }
    }
}
