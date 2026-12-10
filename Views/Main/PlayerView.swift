import SwiftUI

/// The main window's player, as in the Music app on macOS 27: a floating glass
/// capsule centered over the content. Transport on the left, the "LCD" (cover,
/// title, "artist — album" and a thin seek line) in the middle, panel toggles
/// and volume on the right. Controls are monochrome; the accent marks only what
/// is switched on (shuffle, repeat, an open panel).
struct PlayerView: View {
    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject var playbackPresentation: PlaybackPresentationObservation
    @ObservedObject var playlistTransport: PlaylistTransportObservation
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var rightSidebarContent: RightSidebarContent

    /// The volume slider is open in place of the panel buttons.
    @State var showingVolume = false
    /// The level the speaker in the volume pill restores after a mute.
    @State var volumeBeforeMute: Float = 0.7
    @State private var isHoveringPlayer = false
    @State private var volumeCollapseTask: Task<Void, Never>?
    @Namespace var glassNamespace

    init(
        playbackManager: PlaybackManager,
        playlistManager: PlaylistManager,
        rightSidebarContent: Binding<RightSidebarContent>
    ) {
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        playbackPresentation = playbackManager.presentationObservation
        playlistTransport = playlistManager.transportObservation
        _rightSidebarContent = rightSidebarContent
    }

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
                track: playbackPresentation.currentTrack,
                artwork: playbackPresentation.artwork,
                contextMenuItems: currentTrackContextMenuItems,
                playlistManager: playlistManager
            )
            .equatable()
            .overlay(alignment: .bottom) {
                if hasCurrentTrack {
                    PlayerProgressBar(playbackManager: playbackManager)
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
                isActive: playlistTransport.isShuffleEnabled,
                isToggle: true,
                help: playlistTransport.isShuffleEnabled ? String(localized: "Disable Shuffle") : String(localized: "Enable Shuffle")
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
                PlayPauseIcon(isPlaying: playbackPresentation.isPlaying, size: 22, color: .primary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                    .opacity(canPlay ? 1 : Self.disabledOpacity)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(!canPlay)
            .accessibilityLabel(playbackPresentation.isPlaying ? String(localized: "Pause Playback") : String(localized: "Play"))
            .help(playbackPresentation.isPlaying ? String(localized: "Pause Playback") : String(localized: "Play"))
            .id("playPause")

            capsuleButton(Icons.forwardFill, size: 15, weight: .medium, help: String(localized: "Next")) {
                playlistManager.playNextTrack()
            }

            capsuleButton(
                Icons.repeatIcon(for: playlistTransport.repeatMode),
                size: 11,
                isActive: playlistTransport.repeatMode != .off,
                isToggle: true,
                help: playlistTransport.repeatMode.tooltip
            ) { playlistManager.toggleRepeatMode() }
        }
    }
}

#Preview {
    struct PreviewWrapper: View {
        @State private var rightSidebarContent: RightSidebarContent = .none

        var body: some View {
            let coordinator = AppCoordinator()
            PlayerView(
                playbackManager: coordinator.playbackManager,
                playlistManager: coordinator.playlistManager,
                rightSidebarContent: $rightSidebarContent
            )
                .environmentObject(coordinator.playbackManager)
                .environmentObject(coordinator.playlistManager)
                .environmentObject(coordinator.libraryManager)
                .environmentObject(coordinator.playbackManager.playbackProgressState)
                .padding(40)
        }
    }

    return PreviewWrapper()
}
