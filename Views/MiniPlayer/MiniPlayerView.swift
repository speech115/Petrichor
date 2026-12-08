//
// MiniPlayerView
//
// Root view of the mini player window. Shows edge-to-edge album artwork with
// playback controls + progress revealed on hover behind a glass scrim, and a
// floating top-right toolbar (Queue / Lyrics) that expands the window taller to
// show those panels (over an artwork-derived gradient) below the artwork.
//
// The window is user-resizable: it scales proportionally, always keeping the
// artwork square, between a minimum and maximum side. Sizing is driven against
// the captured NSWindow (aspect ratio + min/max) rather than SwiftUI's automatic
// window sizing.
//

import AppKit
import SwiftUI

enum MiniPlayerPanel: String {
    case none
    case queue
    case lyrics
}

let miniPlayerPanelStateKey = "miniPlayerPanelState"

/// Glass-like backdrop that fades from transparent at the top into a blurred scrim at
/// the bottom, so the controls blend into the artwork rather than a hard opaque panel.
/// Kept separate (and Equatable) so it only re-renders when the scrim color changes,
/// not on the mini player's play/pause re-renders.
struct MiniPlayerControlScrim: View, Equatable {
    let scrimColor: Color

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.clear, scrimColor.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )

            FocusStableMaterial()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.5), location: 0.45),
                            .init(color: .black.opacity(0.9), location: 0.75),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .allowsHitTesting(false)
    }
}

struct MiniPlayerView: View {
    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager

    @Environment(\.colorScheme)
    var colorScheme
    @AppStorage("miniPlayerAlwaysOnTop")
    var miniPlayerAlwaysOnTop = false
    @AppStorage("useArtworkColors")
    private var useArtworkColors = true
    @AppStorage("tintPlaybackControls")
    private var tintPlaybackControls = true
    @AppStorage("tintNowPlayingBackground")
    private var tintNowPlayingBackground = true
    // Persisted independently from the main window's queue/lyrics state so the
    // mini player remembers its own panel across relaunches.
    @AppStorage(miniPlayerPanelStateKey)
    var panel: MiniPlayerPanel = .none

    @State var isHovering = false
    @State var cachedArtwork: NSImage?
    @State var currentTrackId: String?
    @State var cachedArtworkByteCount: Int?
    @State var miniWindow: NSWindow?
    @State var gradientColors: [Color] = []
    @State var showingClearConfirmation = false
    @State var dragStartOrigin: CGPoint?
    @State var dragStartMouse: CGPoint?

    let minSide: CGFloat = 260
    let maxSide: CGFloat = 560
    // Extra height (as a fraction of the artwork side) added below the square
    // artwork when a panel is open. Keeping it proportional preserves a constant
    // window aspect ratio, so the artwork stays square at every size.
    let panelRatio: CGFloat = 1.15

    // Borderless windows don't get the system's corner radius, so we clip to
    // match the system's window corner radius ourselves.
    let cornerRadius: CGFloat = 24

    var hasCurrentTrack: Bool {
        playbackManager.currentTrack != nil
    }

    /// Artwork's primary dominant color, used to tint the play/pause button,
    /// progress bar, and the queue's current-track highlight. Falls back to the
    /// accent color when artwork colors are unavailable or disabled.
    /// `cachedDominantColors` is cache-only per track, so this is cheap.
    private var controlsUseArtworkTint: Bool {
        useArtworkColors && tintPlaybackControls
    }

    var backgroundUsesArtwork: Bool {
        useArtworkColors && tintNowPlayingBackground
    }

    var artworkTint: Color {
        NowPlayingArtwork.tint(for: playbackManager.currentTrack, useArtworkTint: controlsUseArtworkTint)
    }

    /// Legible, mode-adjusted dominant color for the secondary controls, keyed off
    /// the actual scrim luminance (not just the appearance) so it stays readable even
    /// when an artwork-tinted scrim is darker/lighter than the mode would suggest.
    var controlColor: Color {
        NowPlayingArtwork.controlColor(
            for: playbackManager.currentTrack,
            useArtworkTint: controlsUseArtworkTint,
            isDarkBackground: overlayIsDark
        )
    }

    /// Prev/next icon color: the artwork control color when tinting is on, otherwise
    /// the adaptive overlay color so it stays readable over the scrim.
    var transportColor: Color {
        controlsUseArtworkTint ? controlColor : overlayTextColor
    }

    /// Bottom color of the hover scrim: a mode-aware muted dominant when the Mini
    /// Player / Immersive background tint is on, otherwise the plain window backdrop
    /// (light in light mode, dark in dark mode) so the controls read exactly like the
    /// main player bar. This is a background, so it follows the background tint toggle
    /// rather than the controls toggle.
    var controlScrimColor: Color {
        let fallback: Color = colorScheme == .dark ? .black : .white
        guard backgroundUsesArtwork, let dominant = playbackManager.currentTrack?.cachedDominantColors?.first else {
            return fallback
        }
        return ImageUtils.backgroundGradientColors(from: [dominant], isDark: colorScheme == .dark).first ?? fallback
    }

    /// Whether the scrim behind the hover overlay reads as dark, from its dominant
    /// color's luminance. Mirrors the immersive overlay's adaptive-text logic so the
    /// title/artist and control glyphs flip black/white to stay readable.
    var overlayIsDark: Bool {
        NowPlayingArtwork.luminance(of: controlScrimColor) < 0.6
    }

    /// Black or white, whichever keeps the overlay text/glyphs legible over the scrim.
    var overlayTextColor: Color {
        overlayIsDark ? .white : .black
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                artwork(side: geo.size.width)

                if panel != .none {
                    expandedPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
        }
        .frame(minWidth: minSide, minHeight: minSide)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .captureMiniPlayerWindow { window in
            miniWindow = window
            applyWindowSizing(animated: false)
            applyWindowLevel()
            roundWindowCorners(window)
        }
        .onAppear {
            refreshArtwork()
            updateGradientColors()
        }
        .onChange(of: miniPlayerAlwaysOnTop) {
            applyWindowLevel()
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
    }
}
