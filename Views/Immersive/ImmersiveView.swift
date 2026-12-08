//
// ImmersiveView
//
// An immersive mode showing now playing view along with ability to show
// current playback queue or lyrics on the side.
// Presented as an in-window overlay (a ZStack layer in ContentView) that
// covers the entire main window edge-to-edge.
//

import AppKit
import SwiftUI

enum ImmersivePanel: String {
    case none
    case queue
    case lyrics
}

let immersivePanelStateKey = "immersivePanelState"

struct ImmersiveLayout {
    let scale: CGFloat
    let padding: CGFloat
    let spacing: CGFloat
    let blockWidth: CGFloat
    let artSide: CGFloat
    let blockHeight: CGFloat

    var titleFontSize: CGFloat { 22 * scale }
    var artistFontSize: CGFloat { 16 * scale }
    var titleSpacing: CGFloat { 6 * scale }
    var columnSpacing: CGFloat { 20 * scale }
    var controlsSpacing: CGFloat { 16 * scale }
    var controlsScale: CGFloat { min(scale, 2.0) }
    var lyricsFontSize: CGFloat { 20 * scale }
    var cornerRadius: CGFloat { 12 * scale }
    var headerHorizontalPadding: CGFloat { 16 * scale }
    var headerVerticalPadding: CGFloat { 14 * scale }
    var headerSpacing: CGFloat { 12 * scale }
    var headerTitleFontSize: CGFloat { 15 * scale }
    var headerCaptionFontSize: CGFloat { 12 * scale }
    var headerIconSize: CGFloat { 13 * scale }
}

struct ImmersiveView: View {
    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager

    /// Owned by ContentView; the close button / Esc set this false to dismiss.
    @Binding var isPresented: Bool

    @Environment(\.colorScheme)
    var colorScheme

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true
    @AppStorage("tintPlaybackControls")
    private var tintPlaybackControls = true
    @AppStorage("tintNowPlayingBackground")
    private var tintNowPlayingBackground = true

    @AppStorage(immersivePanelStateKey)
    var panel: ImmersivePanel = .none
    @State var cachedArtwork: NSImage?
    @State var currentTrackId: String?
    @State var cachedArtworkByteCount: Int?
    @State var gradientColors: [Color] = []

    // Cached alongside gradientColors so the ~10 text/border call sites read a
    // stored value instead of re-deriving luminance on every body evaluation.
    @State var adaptiveText: Color = .white
    @State var showingClearConfirmation = false

    // Gates the gradient crossfade so the first (seeded) gradient appears instantly
    // and slides up with the view, rather than fading in independently. Later track
    // changes do crossfade.
    @State private var didAppear = false

    /// Artwork/gradient/adaptive color are seeded from ContentView so they're present
    /// on the very first frame; otherwise they'd populate in `onAppear` (after
    /// insertion) and pop/fade in while the view is sliding up.
    init(isPresented: Binding<Bool>, artwork: NSImage?, gradient: [Color], trackID: String?, isDarkMode: Bool) {
        _isPresented = isPresented
        _cachedArtwork = State(initialValue: artwork)
        _gradientColors = State(initialValue: gradient)
        _currentTrackId = State(initialValue: trackID)
        _adaptiveText = State(initialValue: Self.adaptiveTextColor(for: gradient, isDark: isDarkMode))
    }

    var hasCurrentTrack: Bool {
        playbackManager.currentTrack != nil
    }

    private var controlsUseArtworkTint: Bool {
        useArtworkColors && tintPlaybackControls
    }

    var backgroundUsesArtwork: Bool {
        useArtworkColors && tintNowPlayingBackground
    }

    var artworkTint: Color {
        NowPlayingArtwork.tint(for: playbackManager.currentTrack, useArtworkTint: controlsUseArtworkTint)
    }

    /// Whether the immersive background reads as dark: the gradient (under its scrim)
    /// when tinting is on, or the plain window background's appearance when it's off.
    /// Drives both the adaptive text and whether the tinted controls brighten/deepen.
    private var backgroundIsDark: Bool {
        Self.backgroundIsDark(for: gradientColors, isDark: colorScheme == .dark)
    }

    /// Legible, mode-adjusted dominant color for the secondary controls, brightened or
    /// deepened to match the actual background rather than always assuming dark.
    var controlColor: Color {
        NowPlayingArtwork.controlColor(
            for: playbackManager.currentTrack,
            useArtworkTint: controlsUseArtworkTint,
            isDarkBackground: backgroundIsDark
        )
    }

    /// Prev/next icon color: the artwork control color when tinting is on, otherwise
    /// the adaptive neutral so it stays legible on the plain window background.
    var transportColor: Color {
        controlsUseArtworkTint ? controlColor : adaptiveText
    }

    /// Whether the background reads as dark: with no gradient (tinting off) the plain
    /// window background follows the appearance; otherwise it's the gradient's average
    /// luminance under the 0.25 black scrim.
    private static func backgroundIsDark(for gradient: [Color], isDark: Bool) -> Bool {
        guard !gradient.isEmpty else { return isDark }
        // The background draws a 0.25 black scrim, so scale luminance by 0.75.
        let average = gradient.reduce(CGFloat(0)) { $0 + NowPlayingArtwork.luminance(of: $1) * 0.75 } / CGFloat(gradient.count)
        return average <= 0.55
    }

    /// White or black foreground, whichever stays legible against the background.
    static func adaptiveTextColor(for gradient: [Color], isDark: Bool) -> Color {
        backgroundIsDark(for: gradient, isDark: isDark) ? .white : .black
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                content(in: geo)
                floatingToolbar
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .background(escapeKeyCatcher)
        .onExitCommand { close() }
        .onAppear {
            // Artwork/gradient/adaptive color are already seeded via init. Open the
            // gradient-crossfade gate after the first frame so subsequent track
            // changes crossfade while the initial gradient slid in untouched.
            DispatchQueue.main.async { didAppear = true }
        }
        .onChange(of: playbackManager.currentTrack?.id) {
            refreshArtwork()
            updateGradientColors()
        }
        .onChange(of: playbackManager.nowPlayingArtwork.shown?.trackID) {
            refreshArtwork()
        }
        .onChange(of: NowPlayingArtwork.artworkByteCount(for: playbackManager.nowPlayingArtwork.shown)) {
            refreshArtwork()
            updateGradientColors()
        }
        .onChange(of: colorScheme) {
            updateGradientColors()
        }
        .onChange(of: backgroundUsesArtwork) {
            updateGradientColors()
        }
        .clearQueueConfirmation(isPresented: $showingClearConfirmation) {
            playlistManager.clearQueue()
        }
    }

    // MARK: - Background

    private var background: some View {
        ZStack {
            if !gradientColors.isEmpty {
                Color.black

                GradientBackground(colors: gradientColors)
                    .animation(didAppear ? .easeInOut(duration: AnimationDuration.standardDuration) : nil, value: gradientColors)

                // A uniform dark scrim keeps the light transport controls, title, and
                // panel chrome legible over the artwork gradient.
                Color.black.opacity(0.25)
            } else {
                // Tinting off: match the app's standard window background rather than a
                // forced dark backdrop; the controls/text adapt via `adaptiveText`.
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .ignoresSafeArea()
    }

    func makeLayout(for size: CGSize) -> ImmersiveLayout {
        // Change the value `20.0` to anything between 0 to 100 to adjust scaling %
        let scale = max(0.8, min(min(size.width / 1440, size.height / 900) * (1 - 15.0 / 100), 2.4))
        let padding = 40 * scale
        let spacing = 100 * scale
        let maxBlockWidth = max(220, (size.width - (padding * 2) - spacing) / 2)
        let blockWidth = max(220, min(460 * scale, maxBlockWidth))
        let reservedHeight = 176 * scale
        let artSide = max(140, min(blockWidth, size.height - (padding * 2) - reservedHeight))
        let blockHeight = artSide + reservedHeight

        return ImmersiveLayout(
            scale: scale,
            padding: padding,
            spacing: spacing,
            blockWidth: blockWidth,
            artSide: artSide,
            blockHeight: blockHeight
        )
    }
}
