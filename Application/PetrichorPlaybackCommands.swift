//
//  PetrichorPlaybackCommands.swift
//  Petrichor
//
//  Controls, Song, View, and Window menu commands for PetrichorApp (macOS).
//

import SwiftUI

extension PetrichorApp {
    private var currentTrack: Track? {
        appCoordinator?.playbackManager.currentTrack
    }

    // MARK: - Playback Menu Commands

    @CommandsBuilder
    func playbackMenuCommands() -> some Commands {
        CommandMenu("Controls") { controlsMenuBody() }
        CommandMenu("Song") { songMenuBody() }
    }

    @ViewBuilder
    private func controlsMenuBody() -> some View {
        playPauseMenuItem()
        stopMenuItem()
        nextMenuItem()
        previousMenuItem()
        seekForwardMenuItem()
        seekBackwardMenuItem()
        Divider()
        goToCurrentSongMenuItem()
        Divider()
        volumeMenuItems()
        Divider()
        shuffleMenu()
        repeatMenu()
    }

    @ViewBuilder
    private func songMenuBody() -> some View {
        songInfoMenuItem()
        Divider()
        Button("Show Album in Library") {
            currentTrack.map(TrackContextMenu.goToAlbum(of:))
        }
        .disabled(currentTrack == nil)
        Button("Show Artist in Library") {
            currentTrack.map(TrackContextMenu.goToArtist(of:))
        }
        .disabled(currentTrack == nil)
        Divider()
        favoriteMenuItem()
        Divider()
        Button("Reveal in Finder") {
            if let track = currentTrack {
                NSWorkspace.shared.selectFile(track.url.path, inFileViewerRootedAtPath: "")
            }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(currentTrack == nil)
    }

    private func playPauseMenuItem() -> some View {
        Button {
            if currentTrack != nil {
                appCoordinator?.playbackManager.togglePlayPause()
            }
        } label: {
            Label(
                appCoordinator?.playbackManager.isPlaying == true
                    ? String(localized: "Pause Playback") : String(localized: "Play"),
                systemImage: Icons.playPauseFill
            )
        }
        .keyboardShortcut(" ", modifiers: [])
        .disabled(currentTrack == nil)
    }

    private func stopMenuItem() -> some View {
        Button("Stop") { appCoordinator?.playbackManager.stop() }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(currentTrack == nil)
    }

    private func goToCurrentSongMenuItem() -> some View {
        Button("Go to Current Song") { currentTrack.map(TrackContextMenu.goToAlbum(of:)) }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(currentTrack == nil)
    }

    private func songInfoMenuItem() -> some View {
        Button("Get Info") {
            if let track = currentTrack {
                NotificationCenter.default.post(name: .showTrackInfo, object: nil, userInfo: ["track": track])
            }
        }
        .keyboardShortcut("i", modifiers: .command)
        .disabled(currentTrack == nil)
    }

    private func favoriteMenuItem() -> some View {
        Button {
            if let track = currentTrack {
                appCoordinator?.playlistManager.toggleFavorite(for: track)
                menuUpdateTrigger = UUID()
            }
        } label: {
            let isFavorite = currentTrack?.isFavorite == true
            Label(
                isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                systemImage: isFavorite ? Icons.starFill : Icons.star
            )
        }
        .disabled(currentTrack == nil)
        .id(menuUpdateTrigger)
    }

    private func shuffleMenu() -> some View {
        Menu("Shuffling") {
            ForEach([true, false], id: \.self) { isOn in
                Toggle(isOn: Binding(
                    get: { appCoordinator?.playlistManager.isShuffleEnabled == isOn },
                    set: { _ in
                        guard let playlistManager = appCoordinator?.playlistManager,
                              playlistManager.isShuffleEnabled != isOn else { return }
                        playlistManager.toggleShuffle()
                        menuUpdateTrigger = UUID()
                    }
                )) {
                    if isOn { Text("Turn On") } else { Text("Turn Off") }
                }
            }
        }
        .id(menuUpdateTrigger)
    }

    private func repeatMenu() -> some View {
        Menu("Repeat") {
            ForEach([RepeatMode.off, .all, .one], id: \.self) { mode in
                Toggle(isOn: Binding(
                    get: { appCoordinator?.playlistManager.repeatMode == mode },
                    set: { _ in
                        guard let playlistManager = appCoordinator?.playlistManager else { return }
                        for _ in 0..<3 where playlistManager.repeatMode != mode {
                            playlistManager.toggleRepeatMode()
                        }
                        menuUpdateTrigger = UUID()
                    }
                )) {
                    switch mode {
                    case .off: Text("Repeat Mode Off")
                    case .all: Text("Repeat Mode All")
                    case .one: Text("Repeat Mode One")
                    }
                }
            }
        }
        .id(menuUpdateTrigger)
    }

    private func nextMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playNextTrack()
        } label: {
            Label("Next Track", systemImage: Icons.nextFill)
        }
        .keyboardShortcut(.rightArrow, modifiers: .command)
        .disabled(currentTrack == nil)
    }

    private func previousMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.playPreviousTrack()
        } label: {
            Label("Previous Track", systemImage: Icons.previousFIll)
        }
        .keyboardShortcut(.leftArrow, modifiers: .command)
        .disabled(currentTrack == nil)
    }

    private func seekForwardMenuItem() -> some View {
        Button {
            if let playbackManager = appCoordinator?.playbackManager,
               let currentTrack = playbackManager.currentTrack {
                playbackManager.seekTo(time: min(playbackManager.currentTime + 10, currentTrack.duration))
            }
        } label: {
            Label("Seek Forward", systemImage: Icons.forwardFill)
        }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
        .disabled(currentTrack == nil)
    }

    private func seekBackwardMenuItem() -> some View {
        Button {
            if let playbackManager = appCoordinator?.playbackManager,
               playbackManager.currentTrack != nil {
                playbackManager.seekTo(time: max(playbackManager.currentTime - 10, 0))
            }
        } label: {
            Label("Seek Backward", systemImage: Icons.backwardFill)
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
        .disabled(currentTrack == nil)
    }

    @ViewBuilder
    private func volumeMenuItems() -> some View {
        Button {
            guard let playbackManager = appCoordinator?.playbackManager else { return }
            playbackManager.setVolume(min(playbackManager.volume + 0.05, 1.0))
        } label: {
            Label("Volume Up", systemImage: Icons.volumeIncrease)
        }
        .keyboardShortcut(.upArrow, modifiers: .command)

        Button("Set Volume to Maximum") { appCoordinator?.playbackManager.setVolume(1.0) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .shift])

        Button {
            guard let playbackManager = appCoordinator?.playbackManager else { return }
            playbackManager.setVolume(max(playbackManager.volume - 0.05, 0.0))
        } label: {
            Label("Volume Down", systemImage: Icons.volumeDecrease)
        }
        .keyboardShortcut(.downArrow, modifiers: .command)

        Button("Set Volume to Minimum") { appCoordinator?.playbackManager.setVolume(0.0) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
    }

    // MARK: - Window & View Menu Commands

    @CommandsBuilder
    func windowMenuCommands() -> some Commands {
        CommandGroup(before: .windowList) {
            Button { openWindow(id: "equalizer") } label: {
                Label("Equalizer", systemImage: "slider.vertical.3")
            }
            .keyboardShortcut("e", modifiers: [.command, .option])

            Button { MiniPlayerWindowManager.shared.show() } label: {
                Label("Mini Player", systemImage: Icons.miniPlayer)
            }
            .keyboardShortcut("m", modifiers: [.command, .option])
            .disabled(currentTrack == nil)

            Button {
                NotificationCenter.default.post(name: .toggleImmersivePlayer, object: nil)
            } label: {
                Label("Immersive Mode", systemImage: Icons.immersive)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(currentTrack == nil)

            Divider()
        }
    }

    @CommandsBuilder
    func viewMenuCommands() -> some Commands {
        CommandGroup(after: .toolbar) {
            Button {
                NotificationCenter.default.post(name: .focusSearchField, object: nil)
            } label: {
                Label("Find", systemImage: Icons.magnifyingGlass)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])

            Button("Show Playing Next") {
                NotificationCenter.default.post(name: .toggleSidePanel, object: RightSidebarContent.queue)
            }
            .keyboardShortcut("u", modifiers: [.command, .option])

            Button("Show Song Lyrics") {
                NotificationCenter.default.post(name: .toggleSidePanel, object: RightSidebarContent.lyrics)
            }
            .keyboardShortcut("u", modifiers: [.command, .control])

            Toggle(isOn: $miniPlayerAlwaysOnTop) {
                Label("Keep Mini Player always on top", systemImage: Icons.miniPlayer)
            }
        }
    }
}
