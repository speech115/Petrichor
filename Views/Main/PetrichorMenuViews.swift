//
//  PetrichorMenuViews.swift
//  Petrichor
//
//  Focused menu-command views observing narrow playback and transport slices
//  so menu updates never invalidate the root PetrichorApp scene graph.
//

#if os(macOS)
import SwiftUI

struct ControlsMenuContent: View {
    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject private var presentation: PlaybackPresentationObservation
    @ObservedObject private var transport: PlaylistTransportObservation

    init(playbackManager: PlaybackManager, playlistManager: PlaylistManager) {
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        presentation = playbackManager.presentationObservation
        transport = playlistManager.transportObservation
    }

    private var hasTrack: Bool { presentation.currentTrack != nil }

    var body: some View {
        Button {
            if hasTrack { playbackManager.togglePlayPause() }
        } label: {
            Label(
                presentation.isPlaying ? String(localized: "Pause Playback") : String(localized: "Play"),
                systemImage: Icons.playPauseFill
            )
        }
        .keyboardShortcut(" ", modifiers: [])
        .disabled(!hasTrack)

        Button("Stop") { playbackManager.stop() }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!hasTrack)

        trackNavigationItems
        Divider()
        Button("Go to Current Song") { presentation.currentTrack.map(TrackContextMenu.goToAlbum(of:)) }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!hasTrack)
        Divider()
        volumeItems
        Divider()
        shuffleMenu
        repeatMenu
    }

    @ViewBuilder private var trackNavigationItems: some View {
        Button { playlistManager.playNextTrack() } label: {
            Label("Next Track", systemImage: Icons.nextFill)
        }
        .keyboardShortcut(.rightArrow, modifiers: .command)
        .disabled(!hasTrack)

        Button { playlistManager.playPreviousTrack() } label: {
            Label("Previous Track", systemImage: Icons.previousFIll)
        }
        .keyboardShortcut(.leftArrow, modifiers: .command)
        .disabled(!hasTrack)

        Button {
            if let track = playbackManager.currentTrack {
                playbackManager.seekTo(time: min(playbackManager.currentTime + 10, track.duration))
            }
        } label: {
            Label("Seek Forward", systemImage: Icons.forwardFill)
        }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
        .disabled(!hasTrack)

        Button {
            if playbackManager.currentTrack != nil {
                playbackManager.seekTo(time: max(playbackManager.currentTime - 10, 0))
            }
        } label: {
            Label("Seek Backward", systemImage: Icons.backwardFill)
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
        .disabled(!hasTrack)
    }

    @ViewBuilder private var volumeItems: some View {
        Button { playbackManager.setVolume(min(playbackManager.volume + 0.05, 1.0)) } label: {
            Label("Volume Up", systemImage: Icons.volumeIncrease)
        }
        .keyboardShortcut(.upArrow, modifiers: .command)

        Button("Set Volume to Maximum") { playbackManager.setVolume(1.0) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .shift])

        Button { playbackManager.setVolume(max(playbackManager.volume - 0.05, 0.0)) } label: {
            Label("Volume Down", systemImage: Icons.volumeDecrease)
        }
        .keyboardShortcut(.downArrow, modifiers: .command)

        Button("Set Volume to Minimum") { playbackManager.setVolume(0.0) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
    }

    private var shuffleMenu: some View {
        Menu("Shuffling") {
            ForEach([true, false], id: \.self) { isOn in
                Toggle(isOn: Binding(
                    get: { transport.isShuffleEnabled == isOn },
                    set: { _ in
                        guard playlistManager.isShuffleEnabled != isOn else { return }
                        playlistManager.toggleShuffle()
                    }
                )) {
                    if isOn { Text("Turn On") } else { Text("Turn Off") }
                }
            }
        }
    }

    private var repeatMenu: some View {
        Menu("Repeat") {
            ForEach([RepeatMode.off, .all, .one], id: \.self) { mode in
                Toggle(isOn: Binding(
                    get: { transport.repeatMode == mode },
                    set: { _ in
                        for _ in 0..<3 where playlistManager.repeatMode != mode {
                            playlistManager.toggleRepeatMode()
                        }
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
    }
}

struct SongMenuContent: View {
    let playlistManager: PlaylistManager
    @ObservedObject private var presentation: PlaybackPresentationObservation

    init(playbackManager: PlaybackManager, playlistManager: PlaylistManager) {
        self.playlistManager = playlistManager
        presentation = playbackManager.presentationObservation
    }

    private var currentTrack: Track? { presentation.currentTrack }

    var body: some View {
        Button("Get Info") {
            if let track = currentTrack {
                NotificationCenter.default.post(name: .showTrackInfo, object: nil, userInfo: ["track": track])
            }
        }
        .keyboardShortcut("i", modifiers: .command)
        .disabled(currentTrack == nil)

        Divider()
        Button("Show Album in Library") { currentTrack.map(TrackContextMenu.goToAlbum(of:)) }
            .disabled(currentTrack == nil)
        Button("Show Artist in Library") { currentTrack.map(TrackContextMenu.goToArtist(of:)) }
            .disabled(currentTrack == nil)
        Divider()

        Button {
            if let track = currentTrack { playlistManager.toggleFavorite(for: track) }
        } label: {
            let isFavorite = currentTrack?.isFavorite == true
            Label(
                isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                systemImage: isFavorite ? Icons.starFill : Icons.star
            )
        }
        .disabled(currentTrack == nil)

        Divider()
        Button("Reveal in Finder") {
            if let track = currentTrack {
                NSWorkspace.shared.selectFile(track.url.path, inFileViewerRootedAtPath: "")
            }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(currentTrack == nil)
    }
}

struct WindowPlayerMenuItems: View {
    @ObservedObject private var availability: PlaybackAvailabilityObservation

    init(playbackManager: PlaybackManager) {
        availability = playbackManager.availabilityObservation
    }

    var body: some View {
        Button { MiniPlayerWindowManager.shared.show() } label: {
            Label("Mini Player", systemImage: Icons.miniPlayer)
        }
        .keyboardShortcut("m", modifiers: [.command, .option])
        .disabled(!availability.hasCurrentTrack)

        Button {
            NotificationCenter.default.post(name: .toggleImmersivePlayer, object: nil)
        } label: {
            Label("Immersive Mode", systemImage: Icons.immersive)
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .disabled(!availability.hasCurrentTrack)
    }
}
#endif
