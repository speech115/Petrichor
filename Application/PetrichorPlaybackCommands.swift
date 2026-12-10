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
        CommandMenu("Controls") {
            if let appCoordinator {
                ControlsMenuContent(
                    playbackManager: appCoordinator.playbackManager,
                    playlistManager: appCoordinator.playlistManager
                )
            }
        }
        CommandMenu("Song") {
            if let appCoordinator {
                SongMenuContent(
                    playbackManager: appCoordinator.playbackManager,
                    playlistManager: appCoordinator.playlistManager
                )
            }
        }
    }

    // MARK: - Window & View Menu Commands

    @CommandsBuilder
    func windowMenuCommands() -> some Commands {
        CommandGroup(before: .windowList) {
            Button { openWindow(id: "equalizer") } label: {
                Label("Equalizer", systemImage: "slider.vertical.3")
            }
            .keyboardShortcut("e", modifiers: [.command, .option])

            if let appCoordinator {
                WindowPlayerMenuItems(playbackManager: appCoordinator.playbackManager)
            }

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
