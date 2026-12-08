import AppKit
import SwiftUI

extension ImmersiveView {
    // MARK: - Content

    func content(in geo: GeometryProxy) -> some View {
        let layout = makeLayout(for: geo.size)

        return HStack(alignment: .center, spacing: layout.spacing) {
            nowPlayingColumn(layout: layout)

            if panel != .none {
                panelBox(layout: layout)
                    .frame(width: layout.blockWidth, height: layout.blockHeight)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(layout.padding)
        .animation(.easeInOut(duration: AnimationDuration.standardDuration), value: panel)
    }

    private func nowPlayingColumn(layout: ImmersiveLayout) -> some View {
        VStack(spacing: layout.columnSpacing) {
            artworkView(side: layout.artSide, cornerRadius: layout.cornerRadius)

            VStack(spacing: layout.titleSpacing) {
                Text(playbackManager.currentTrack?.title ?? String(localized: "Not Playing"))
                    .font(.system(size: layout.titleFontSize, weight: .semibold))
                    .foregroundColor(adaptiveText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(playbackManager.currentTrack?.displayArtist ?? "")
                    .font(.system(size: layout.artistFontSize))
                    .foregroundColor(adaptiveText.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: layout.artSide)

            VStack(spacing: layout.controlsSpacing) {
                NowPlayingControlsView(
                    tint: artworkTint,
                    accent: controlColor,
                    transport: transportColor,
                    neutral: adaptiveText,
                    scale: layout.controlsScale
                )
                NowPlayingProgressBar(accent: controlColor, neutral: adaptiveText, scale: layout.controlsScale)
            }
            .frame(width: layout.artSide)
        }
        .frame(width: layout.blockWidth, height: layout.blockHeight)
    }

    @ViewBuilder
    private func artworkView(side: CGFloat, cornerRadius: CGFloat) -> some View {
        Group {
            if let image = cachedArtwork {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .overlay(
                        Image(systemName: Icons.musicNote)
                            .font(.system(size: side * 0.2, weight: .light))
                            .foregroundColor(.white.opacity(0.5))
                    )
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 24 * (side / 460), x: 0, y: 12 * (side / 460))
    }

    // MARK: - Panel Box

    private func panelBox(layout: ImmersiveLayout) -> some View {
        VStack(spacing: 0) {
            // Lyrics don't need a header; the queue keeps its count / clear action.
            if panel == .queue {
                panelHeader(layout: layout)
                Divider()
                    .background(adaptiveText)
                    .opacity(0.2)
            }
            panelContent(layout: layout)
        }
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
                .stroke(adaptiveText.opacity(0.15), lineWidth: 0)
        )
    }

    @ViewBuilder
    private func panelContent(layout: ImmersiveLayout) -> some View {
        switch panel {
        case .queue:
            PlayQueueContent(
                accentColor: artworkTint,
                primaryTextColor: adaptiveText,
                secondaryTextColor: adaptiveText.opacity(0.6),
                scale: layout.scale
            )
        case .lyrics:
            TrackLyricsContent(
                fontSize: layout.lyricsFontSize,
                activeColor: adaptiveText,
                inactiveColor: adaptiveText.opacity(0.55)
            )
        case .none:
            EmptyView()
        }
    }

    // Only rendered for the queue panel (lyrics shows no header), so it's queue-specific.
    private func panelHeader(layout: ImmersiveLayout) -> some View {
        HStack(spacing: layout.headerSpacing) {
            Text("Play Queue")
                .font(.system(size: layout.headerTitleFontSize, weight: .semibold))
                .foregroundColor(adaptiveText)

            Spacer()

            Text("\(playlistManager.currentQueue.count) tracks")
                .font(.system(size: layout.headerCaptionFontSize))
                .foregroundColor(adaptiveText.opacity(0.6))

            if !playlistManager.currentQueue.isEmpty {
                Button {
                    showingClearConfirmation = true
                } label: {
                    Image(systemName: Icons.trash)
                        .font(.system(size: layout.headerIconSize))
                        .foregroundColor(adaptiveText.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Clear Queue")
            }
        }
        .padding(.horizontal, layout.headerHorizontalPadding)
        .padding(.vertical, layout.headerVerticalPadding)
    }

    // MARK: - Floating Toolbar

    var floatingToolbar: some View {
        HStack(spacing: 4) {
            PanelToolbarButton(
                isActive: panel == .queue,
                isEnabled: true,
                activeTint: artworkTint,
                activeHelp: String(localized: "Hide Queue"),
                inactiveHelp: String(localized: "Show Queue"),
                action: { toggle(.queue) },
                label: {
                    Image(systemName: Icons.queueList)
                        .font(.system(size: 13))
                }
            )

            PanelToolbarButton(
                isActive: panel == .lyrics,
                isEnabled: hasCurrentTrack,
                activeTint: artworkTint,
                activeHelp: String(localized: "Hide Lyrics"),
                inactiveHelp: String(localized: "Show Lyrics"),
                action: { toggle(.lyrics) },
                label: {
                    Image(systemName: Icons.lyricsBubble)
                }
            )

            Divider()
                .frame(height: 16)

            PanelToolbarButton(
                isActive: false,
                isEnabled: true,
                activeTint: artworkTint,
                activeHelp: String(localized: "Close Immersive Mode"),
                inactiveHelp: String(localized: "Close Immersive Mode"),
                action: { close() },
                label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                }
            )
        }
        .padding(6)
        .floatingControlClusterBackground()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(16)
    }

    // MARK: - Esc handling

    /// A zero-size hidden button bound to Esc. `onExitCommand` alone can miss the
    /// key when focus sits elsewhere in the overlay, so this guarantees the first
    /// Esc closes immersive mode. Once closed, a subsequent Esc is left to the
    /// system (e.g. to exit native fullscreen).
    var escapeKeyCatcher: some View {
        Button(action: { close() }, label: { EmptyView() })
            .keyboardShortcut(.cancelAction)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }

    // MARK: - Actions & Helpers

    private func toggle(_ target: ImmersivePanel) {
        withAnimation(.easeInOut(duration: AnimationDuration.standardDuration)) {
            panel = (panel == target) ? .none : target
        }
    }

    func close() {
        withAnimation(.easeInOut(duration: AnimationDuration.immersiveTransition)) {
            isPresented = false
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

    func updateGradientColors() {
        gradientColors = NowPlayingArtwork.gradient(
            for: playbackManager.currentTrack,
            isDark: colorScheme == .dark,
            enabled: backgroundUsesArtwork
        )
        adaptiveText = Self.adaptiveTextColor(for: gradientColors, isDark: colorScheme == .dark)
    }
}
