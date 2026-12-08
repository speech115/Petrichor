import SwiftUI

extension PlayerView {
    // MARK: - Right side

    /// As in the Music app, the volume button opens its slider inside the
    /// capsule, in place of Lyrics, Queue and AirPlay.
    @ViewBuilder var panelButtons: some View {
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
    func capsuleButton(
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

    static let disabledOpacity: Double = 0.3
    static let panelButtonSide: CGFloat = 36

    /// As in the Music app, Play with nothing loaded starts the library.
    var canPlay: Bool {
        hasCurrentTrack || libraryManager.totalTrackCount > 0
    }

    func playLibrary() {
        let tracks = libraryManager.getAllTracks().sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        guard let first = tracks.first else { return }
        playlistManager.playTrack(first, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }

    var hasCurrentTrack: Bool {
        playbackManager.currentTrack != nil
    }

    var currentTrackContextMenuItems: [ContextMenuItem] {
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
