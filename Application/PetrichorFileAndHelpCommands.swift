//
//  PetrichorFileAndHelpCommands.swift
//  Petrichor
//
//  App, File, and Help menu commands for PetrichorApp (macOS).
//

import SwiftUI

extension PetrichorApp {
    // MARK: - App Menu Commands

    @CommandsBuilder
    func appMenuCommands() -> some Commands {
        CommandGroup(replacing: .appSettings) {}
        CommandGroup(replacing: .appInfo) { aboutMenuItem() }
        CommandGroup(after: .appInfo) { settingsMenuItem() }
    }

    private func aboutMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: NSNotification.Name("OpenSettingsAboutTab"), object: nil)
        } label: {
            Label("About Petrichor", systemImage: Icons.infoCircle)
        }
    }

    private func settingsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: NSNotification.Name("OpenSettings"), object: nil)
        } label: {
            Label("Settings…", systemImage: Icons.settings)
        }
        .keyboardShortcut(",", modifiers: .command)
    }

    // MARK: - File Menu Commands

    @CommandsBuilder
    func fileMenuCommands() -> some Commands {
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .newItem) {
            Menu {
                newPlaylistMenuItem()
                newPlaylistFromSelectionMenuItem()
                newSmartPlaylistMenuItem()
            } label: {
                Label("New", systemImage: "plus.square")
            }

            Divider()

            Menu {
                addFolderMenuItem()
                refreshLibraryMenuItem()
            } label: {
                Label("Library", image: "custom.music.note.rectangle.stack")
            }

            Menu {
                importPlaylistsMenuItem()
                exportPlaylistsMenuItem()
            } label: {
                Label("Playlists", systemImage: Icons.musicNoteList)
            }

            Divider()
            closeWindowMenuItem()
        }
    }

    private func closeWindowMenuItem() -> some View {
        Button { closeWindow() } label: { Label("Close", systemImage: "xmark") }
            .keyboardShortcut("w", modifiers: .command)
    }

    private func closeWindow() {
        guard let window = NSApp.keyWindow else { return }
        if window.identifier?.rawValue == WindowIdentifier.mainWindow {
            appCoordinator?.savePlaybackState()
            window.orderOut(nil)
        } else {
            window.close()
        }
    }

    private func newPlaylistMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.showCreatePlaylistModal()
        } label: {
            Label("Playlist", systemImage: Icons.musicNoteList)
        }
        .keyboardShortcut("n", modifiers: .command)
    }

    private func newPlaylistFromSelectionMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .createPlaylistFromSelection, object: nil)
        } label: {
            Label("Playlist from Selection", systemImage: Icons.musicNoteList)
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }

    private func newSmartPlaylistMenuItem() -> some View {
        Button {
            appCoordinator?.playlistManager.showCreateSmartPlaylistModal()
        } label: {
            Label("Smart Playlist", systemImage: Icons.musicNoteList)
        }
        .keyboardShortcut("n", modifiers: [.command, .option])
    }

    private func addFolderMenuItem() -> some View {
        Button {
            guard let libraryManager = appCoordinator?.libraryManager else { return }
            AddFolderPanel.present(then: libraryManager.addFolders)
        } label: {
            Label("Add Folder(s) to Library", systemImage: Icons.folderBadgePlus)
        }
        .keyboardShortcut("o", modifiers: .command)
    }

    private func refreshLibraryMenuItem() -> some View {
        Button {
            appCoordinator?.libraryManager.refreshLibrary()
        } label: {
            Label("Refresh Library Folders", systemImage: Icons.arrowClockwise)
        }
    }

    private func importPlaylistsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .importPlaylists, object: nil)
        } label: {
            Label("Import Playlist…", systemImage: "square.and.arrow.down")
        }
    }

    private func exportPlaylistsMenuItem() -> some View {
        Button {
            NotificationCenter.default.post(name: .exportPlaylists, object: nil)
        } label: {
            Label("Export Playlist…", systemImage: "square.and.arrow.up")
        }
    }

    // MARK: - Help Menu Commands

    @CommandsBuilder
    func helpMenuCommands() -> some Commands {
        CommandGroup(replacing: .help) {
            openURLMenuItem(title: "Project Homepage", systemImage: "globe", urlString: About.appWebsite)
            openURLMenuItem(title: "Support Development", systemImage: "dollarsign.circle", urlString: About.donate)
            Button { openWindow(id: "acknowledgements") } label: {
                Label("License & Acknowledgements", systemImage: "doc.text")
            }
            Divider()
            openURLMenuItem(title: "Petrichor User Guide", systemImage: "book.pages", urlString: About.appWiki)
                .keyboardShortcut("?", modifiers: .command)
            Button { openWindow(id: "report-problem") } label: {
                Label("Report a Problem...", systemImage: "exclamationmark.bubble")
            }
        }
    }

    private func openURLMenuItem(title: LocalizedStringKey, systemImage: String, urlString: String) -> some View {
        Button {
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}
