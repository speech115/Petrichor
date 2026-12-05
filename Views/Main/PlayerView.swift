import AVKit
import SwiftUI

/// The main window's player, as in the Music app on macOS 27: a floating glass
/// capsule centered over the content. Transport on the left, the "LCD" (cover,
/// title, "artist — album" and a thin seek line) in the middle, panel toggles
/// and volume on the right. Controls are monochrome; the accent marks only what
/// is switched on (shuffle, repeat, an open panel).
struct PlayerView: View {
    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var rightSidebarContent: RightSidebarContent

    /// The volume slider is open in place of the panel buttons.
    @State private var showingVolume = false
    /// The level the speaker in the volume pill restores after a mute.
    @State private var volumeBeforeMute: Float = 0.7
    @State private var isHoveringPlayer = false
    @State private var volumeCollapseTask: Task<Void, Never>?
    @Namespace private var glassNamespace

    /// Fixed height of the capsule (58 pt with its glass edge, as the Music app's).
    static let height: CGFloat = 57
    /// Gap between the capsule and the window's bottom edge.
    static let bottomMargin: CGFloat = 19
    /// Lifts the capsule's glass to the Music app's shade (#414040 on a dark
    /// window, white on a light one).
    static let glassTint = Color.white.opacity(0.08)
    /// Space lists leave at their end so their last row clears the capsule.
    static let reservedHeight: CGFloat = height + bottomMargin + 10

    var body: some View {
        HStack(spacing: 6) {
            transport

            PlayerLCD(
                track: playbackManager.currentTrack,
                artwork: playbackManager.nowPlayingArtwork.shown,
                contextMenuItems: currentTrackContextMenuItems,
                playlistManager: playlistManager
            )
            .equatable()
            .overlay(alignment: .bottom) {
                if hasCurrentTrack {
                    PlayerProgressBar()
                        .padding(.leading, PlayerLCD.textInset)
                        .padding(.trailing, 8)
                }
            }
            // The LCD gives way first when the content column is narrow.
            .frame(minWidth: 120, maxWidth: 380)
            .layoutPriority(-1)

            panelButtons
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .glassEffect(.regular.tint(Self.glassTint).interactive(), in: Capsule())
        // The open volume pill folds back once the pointer leaves the player,
        // as in the Music app.
        .onHover { hovering in
            isHoveringPlayer = hovering
            volumeCollapseTask?.cancel()
            guard !hovering, showingVolume else { return }
            volumeCollapseTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, !isHoveringPlayer else { return }
                showingVolume = false
            }
        }
        .onDisappear {
            volumeCollapseTask?.cancel()
        }
    }

    // MARK: - Transport

    /// Sizes as the Music app's: 28 pt buttons edge to edge around a 36 pt
    /// Play, shuffle and repeat at 11 pt, previous and next at 15 pt medium.
    private var transport: some View {
        HStack(spacing: 0) {
            capsuleButton(
                Icons.shuffleFill,
                size: 11,
                isActive: playlistManager.isShuffleEnabled,
                isToggle: true,
                help: playlistManager.isShuffleEnabled ? String(localized: "Disable Shuffle") : String(localized: "Enable Shuffle")
            ) { playlistManager.toggleShuffle() }

            capsuleButton(Icons.backwardFill, size: 15, weight: .medium, help: String(localized: "Previous")) {
                playlistManager.playPreviousTrack()
            }

            Button {
                if hasCurrentTrack {
                    playbackManager.togglePlayPause()
                } else {
                    playLibrary()
                }
            } label: {
                PlayPauseIcon(isPlaying: playbackManager.isPlaying, size: 22, color: .primary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                    .opacity(canPlay ? 1 : Self.disabledOpacity)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(!canPlay)
            .accessibilityLabel(playbackManager.isPlaying ? String(localized: "Pause Playback") : String(localized: "Play"))
            .help(playbackManager.isPlaying ? String(localized: "Pause Playback") : String(localized: "Play"))
            .id("playPause")

            capsuleButton(Icons.forwardFill, size: 15, weight: .medium, help: String(localized: "Next")) {
                playlistManager.playNextTrack()
            }

            capsuleButton(
                Icons.repeatIcon(for: playlistManager.repeatMode),
                size: 11,
                isActive: playlistManager.repeatMode != .off,
                isToggle: true,
                help: playlistManager.repeatMode.tooltip
            ) { playlistManager.toggleRepeatMode() }
        }
    }

    // MARK: - Right side

    /// As in the Music app, the volume button opens its slider inside the
    /// capsule, in place of Lyrics, Queue and AirPlay.
    @ViewBuilder private var panelButtons: some View {
        let content = HStack(spacing: 1) {
            // Only a song has a menu: with nothing loaded the Music app shows no "…".
            if hasCurrentTrack {
                moreMenu
            }

            if showingVolume {
                volumePill
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            } else {
                panelToggles
                    .transition(.opacity)
                volumeButton
            }
        }
        .animation(.snappy(duration: 0.25), value: showingVolume)

        GlassEffectContainer(spacing: 8) {
            content
        }
    }

    /// 36 pt buttons 1 pt apart with 17 pt medium glyphs, as the Music app's.
    private var panelToggles: some View {
        HStack(spacing: 1) {
            capsuleButton(
                // The Music app's lyrics glyph.
                Icons.lyricsBubble,
                size: 17,
                weight: .medium,
                side: Self.panelButtonSide,
                isActive: rightSidebarContent == .lyrics,
                help: rightSidebarContent == .lyrics ? String(localized: "Hide Lyrics") : String(localized: "Show Lyrics")
            ) {
                rightSidebarContent = rightSidebarContent == .lyrics ? .none : .lyrics
            }

            capsuleButton(
                Icons.queueList,
                size: 17,
                weight: .medium,
                side: Self.panelButtonSide,
                isActive: rightSidebarContent == .queue,
                enabled: true,
                help: rightSidebarContent == .queue ? String(localized: "Hide Queue") : String(localized: "Show Queue")
            ) {
                rightSidebarContent = rightSidebarContent == .queue ? .none : .queue
            }

            AirPlayButton()
                .frame(width: Self.panelButtonSide, height: Self.panelButtonSide)
                .help("AirPlay")
        }
    }

    /// The open volume control: a native slider and the speaker mute button
    /// inside an interactive glass pill, as in the Music app.
    @ViewBuilder private var volumePill: some View {
        let pill = HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { Double(playbackManager.volume) },
                    set: { playbackManager.setVolume(Float($0)) }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .tint(.primary)
            .frame(width: 104)
            .accessibilityLabel(String(localized: "Volume"))

            // The speaker mutes and unmutes, as the Music app's does.
            Button(action: toggleMute) {
                Image(systemName: volumeIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 22, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ControlButtonStyle())
            .help(isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
            .accessibilityLabel(isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 36)

        pill
            .glassEffect(.regular.interactive(), in: Capsule())
            .glassEffectID("volume", in: glassNamespace)
    }

    private var moreMenu: some View {
        Menu {
            if !currentTrackContextMenuItems.isEmpty {
                TrackContextMenuContent(items: currentTrackContextMenuItems)
                Divider()
            }
            Button("Open Mini Player", systemImage: Icons.miniPlayer) {
                MiniPlayerWindowManager.shared.show()
            }
            Button("Open Immersive Mode", systemImage: Icons.immersive) {
                // Routed through ContentView to centralize the open animation + toolbar handling.
                NotificationCenter.default.post(name: .toggleImmersivePlayer, object: nil)
            }
            if let track = playbackManager.currentTrack {
                Button("Show Info", systemImage: Icons.infoCircle) {
                    rightSidebarContent = .trackDetail(track)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel(String(localized: "More"))
    }

    @ViewBuilder private var volumeButton: some View {
        let button = Button {
            showingVolume = true
        } label: {
            Image(systemName: volumeIcon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: Self.panelButtonSide, height: Self.panelButtonSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(ControlButtonStyle())
        .help("Volume")
        .accessibilityLabel(String(localized: "Volume"))

        button.glassEffectID("volume", in: glassNamespace)
    }

    // MARK: - Building blocks

    /// A borderless glyph button of the capsule. `isActive` paints it with the
    /// accent, the only color the capsule uses; a toggle that is off (shuffle,
    /// repeat) stays gray, as in the Music app.
    private func capsuleButton(
        _ symbol: String,
        size: CGFloat,
        weight: Font.Weight = .semibold,
        side: CGFloat = 28,
        isActive: Bool = false,
        isToggle: Bool = false,
        enabled: Bool? = nil,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let isEnabled = enabled ?? hasCurrentTrack
        return Button(action: action) {
            Image(systemName: symbol)
            .font(.system(size: size, weight: weight))
            // An explicit style overrides the disabled dimming, so dim by hand.
            .foregroundStyle(
                isActive ? AnyShapeStyle(.tint) : isToggle ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
            )
            .opacity(isEnabled ? 1 : Self.disabledOpacity)
            .frame(width: side, height: side)
            .contentShape(Rectangle())
        }
        .buttonStyle(ControlButtonStyle())
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private static let disabledOpacity: Double = 0.3
    private static let panelButtonSide: CGFloat = 36

    /// As in the Music app, Play with nothing loaded starts the library.
    private var canPlay: Bool {
        hasCurrentTrack || libraryManager.totalTrackCount > 0
    }

    private func playLibrary() {
        let tracks = libraryManager.getAllTracks().sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        guard let first = tracks.first else { return }
        playlistManager.playTrack(first, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }

    private var hasCurrentTrack: Bool {
        playbackManager.currentTrack != nil
    }

    private var currentTrackContextMenuItems: [ContextMenuItem] {
        guard let track = playbackManager.currentTrack else { return [] }
        return TrackContextMenu.createPlayerViewMenuItems(for: track, playlistManager: playlistManager)
    }

    private var volumeIcon: String {
        if isMuted {
            return "speaker.slash.fill"
        } else if playbackManager.volume < 0.33 {
            return "speaker.fill"
        } else if playbackManager.volume < 0.66 {
            return "speaker.wave.2.fill"
        } else {
            // Full volume shows three waves, as the Music app's player.
            return "speaker.wave.3.fill"
        }
    }

    /// Read from the volume, not kept beside it: the menu's volume commands
    /// change the volume without passing through this view.
    private var isMuted: Bool {
        playbackManager.volume < 0.01
    }

    private func toggleMute() {
        if isMuted {
            playbackManager.setVolume(volumeBeforeMute)
        } else {
            volumeBeforeMute = playbackManager.volume
            playbackManager.setVolume(0)
        }
    }
}

// MARK: - LCD

/// The middle of the capsule: cover, title with the favorite star, and
/// "artist — album" with each half linking to its page. Equatable so the
/// play/pause and volume re-renders of the capsule leave it alone.
private struct PlayerLCD: View, Equatable {
    let track: Track?
    let artwork: NowPlayingArtworkHold.Shown?
    let contextMenuItems: [ContextMenuItem]
    let playlistManager: PlaylistManager

    @State private var isHovered = false

    static let artworkSize: CGFloat = 38
    static let height: CGFloat = 44
    /// Where the text (and the seek line under it) starts.
    static let textInset: CGFloat = artworkSize + 10

    static func == (lhs: PlayerLCD, rhs: PlayerLCD) -> Bool {
        lhs.track?.id == rhs.track?.id
            && lhs.track?.isFavorite == rhs.track?.isFavorite
            && lhs.artwork == rhs.artwork
    }

    var body: some View {
        Group {
            if let track {
                HStack(spacing: 10) {
                    CrossfadeArtwork(artwork: artwork, cornerRadius: 4, iconSize: 14, maxPixelSize: 96)
                        .frame(width: Self.artworkSize, height: Self.artworkSize)
                        .onTapGesture {
                            NotificationCenter.default.post(
                                name: NSNotification.Name("ShowTrackInfo"),
                                object: nil,
                                userInfo: ["track": track]
                            )
                        }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Text(track.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(track.title)

                            FavoriteButtonView(
                                trackId: track.id,
                                isFavorite: track.isFavorite,
                                showWhenUnfavorited: isHovered
                            ) {
                                playlistManager.toggleFavorite(for: track)
                            }
                        }

                        HStack(spacing: 0) {
                            Text(track.displayArtist)
                                .link { TrackContextMenu.goToArtist(of: track) }
                            if !track.displayAlbum.isEmpty {
                                Text(" — ")
                                Text(track.displayAlbum)
                                    .link { TrackContextMenu.goToAlbum(of: track) }
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    }
                    // Text at the top, the seek line drawn under it at the bottom.
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                // Centered monochrome mark when idle, matching the Music app's capsule.
                Image(systemName: Icons.musicNote)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(String(localized: "Show Now Playing"))
            }
        }
        .frame(height: Self.height)
        .onHover { isHovered = $0 }
        .contextMenu {
            TrackContextMenuContent(items: contextMenuItems)
        }
    }
}

// MARK: - Custom Button Style

struct ControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1.0)
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

#Preview {
    struct PreviewWrapper: View {
        @State private var rightSidebarContent: RightSidebarContent = .none

        var body: some View {
            let coordinator = AppCoordinator()
            PlayerView(rightSidebarContent: $rightSidebarContent)
                .environmentObject(coordinator.playbackManager)
                .environmentObject(coordinator.playlistManager)
                .environmentObject(coordinator.playbackManager.playbackProgressState)
                .padding(40)
        }
    }

    return PreviewWrapper()
}

/// The Music app's AirPlay button: the system route picker. With no player
/// it routes the Mac's audio output, which the Crescendo engine follows, so
/// picking a speaker moves playback there.
private struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.labelColor, for: .normal)
        picker.setRoutePickerButtonColor(.secondaryLabelColor, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .activeHighlighted)
        return picker
    }

    func updateNSView(_ picker: AVRoutePickerView, context: Context) {}
}
