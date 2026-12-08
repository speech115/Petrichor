import AppKit
import SwiftUI

extension MiniPlayerView {
    // MARK: - Artwork + Overlays

    func artwork(side: CGFloat) -> some View {
        ZStack(alignment: .top) {
            artworkImage(side: side)

            windowButtons
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .animation(.easeInOut(duration: 0.2), value: isHovering)

            topToolbar
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .animation(.easeInOut(duration: 0.2), value: isHovering)

            bottomControls
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .animation(.easeInOut(duration: 0.2), value: isHovering)
        }
        .frame(width: side, height: side)
        .clipped()
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        // Right-click anywhere on the artwork (but not the queue/lyrics drawer below).
        .contextMenu {
            Toggle("Keep always on top", isOn: $miniPlayerAlwaysOnTop)
        }
    }

    @ViewBuilder
    private func artworkImage(side: CGFloat) -> some View {
        Group {
            if let image = cachedArtwork {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(
                        Image(systemName: Icons.musicNote)
                            .font(.system(size: 64, weight: .light))
                            .foregroundColor(.secondary)
                    )
            }
        }
        .contentShape(Rectangle())
        .gesture(windowMoveGesture)
    }

    private var windowButtons: some View {
        VStack {
            HStack {
                MiniPlayerWindowButtons(window: miniWindow)
                Spacer()
            }
            Spacer()
        }
        .padding(12)
    }

    private var topToolbar: some View {
        VStack {
            HStack {
                Spacer()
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
                }
                .padding(6)
                .floatingControlClusterBackground()
            }
            Spacer()
        }
        .padding(12)
    }

    private var bottomControls: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    Text(playbackManager.currentTrack?.title ?? String(localized: "Not Playing"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(overlayTextColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(playbackManager.currentTrack?.displayArtist ?? "")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(overlayTextColor.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity)
                // A shadow opposite the adaptive text color softly separates it from
                // the artwork showing through the upper, more transparent scrim.
                .shadow(color: (overlayIsDark ? Color.black : Color.white).opacity(0.5), radius: 3, x: 0, y: 1)

                NowPlayingControlsView(
                    tint: artworkTint,
                    accent: controlColor,
                    transport: transportColor,
                    neutral: overlayTextColor
                )

                NowPlayingProgressBar(accent: controlColor, neutral: overlayTextColor)
            }
            .padding(.horizontal, 16)
            .padding(.top, 120)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(MiniPlayerControlScrim(scrimColor: controlScrimColor).equatable())
        }
    }

    // MARK: - Expanded Panel

    @ViewBuilder var expandedPanel: some View {
        ZStack {
            // Artwork-derived gradient behind the panel, like TrackDetailView.
            if !gradientColors.isEmpty {
                LinearGradient(
                    colors: gradientColors + [.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .overlay(FocusStableMaterial())
                .animation(.easeInOut(duration: AnimationDuration.standardDuration), value: gradientColors)
            }

            VStack(spacing: 0) {
                panelHeader
                panelContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clearQueueConfirmation(isPresented: $showingClearConfirmation) {
            playlistManager.clearQueue()
        }
    }

    @ViewBuilder private var panelContent: some View {
        switch panel {
        case .queue:
            PlayQueueContent(accentColor: artworkTint)
        case .lyrics:
            TrackLyricsContent()
        case .none:
            EmptyView()
        }
    }

    private var panelHeader: some View {
        HStack(spacing: 12) {
            Button {
                collapsePanel()
            } label: {
                Image(systemName: Icons.xmarkCircleFill)
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)

            Text(panel == .queue ? String(localized: "Play Queue") : String(localized: "Lyrics"))
                .font(.headline)

            Spacer()

            if panel == .queue {
                Text("\(playlistManager.currentQueue.count) tracks")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if !playlistManager.currentQueue.isEmpty {
                    Button {
                        showingClearConfirmation = true
                    } label: {
                        Image(systemName: Icons.trash)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear Queue")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .gesture(windowMoveGesture)
    }
}
