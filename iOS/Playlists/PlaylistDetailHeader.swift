import SwiftUI

enum PlaylistDialog: Equatable {
    case none
    case addSongs
    case rename(String)
    case deleteConfirmation
}

struct PlaylistDetailHeaderView: View {
    let playlist: Playlist
    let isFavorites: Bool
    let tracks: [Track]
    let subtitle: String
    let heroScroll: FavoritesHeroScroll
    let onPlayAll: () -> Void
    let onShuffleAll: () -> Void

    var body: some View {
        if isFavorites {
            FavoritesHeader(
                title: PlaylistDisplay.name(for: playlist),
                subtitle: subtitle,
                scroll: heroScroll,
                playDisabled: tracks.isEmpty,
                onPlay: onPlayAll,
                onShuffle: onShuffleAll
            )
        } else {
            let pin = HomePin.playlist(playlist.id)
            let isPinned = HomePinStore.shared.isPinned(pin)
            DetailHeader(
                onPlay: onPlayAll,
                onShuffle: onShuffleAll,
                playDisabled: tracks.isEmpty,
                title: PlaylistDisplay.name(for: playlist),
                subtitle: subtitle,
                trailingAction: MusicActionRow.TrailingAction(
                    systemImage: isPinned ? "pin.fill" : "pin",
                    label: isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                    isActive: isPinned
                ) { HomePinStore.shared.toggle(pin) }
            ) {
                PlaylistArtworkView(
                    playlist: playlist,
                    tracks: LibraryScreenCache.shared.playlistPreviews[playlist.id] ?? tracks,
                    cornerRadius: 12,
                    iconSize: 56
                )
                .frame(width: 280, height: 280)
            }
        }
    }
}

struct PlaylistDetailMenu: View {
    let playlist: Playlist
    let isFavorites: Bool
    let canEditContent: Bool
    let onAddSongs: () -> Void
    let onEnterEditMode: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Menu {
            if !isFavorites {
                let pin = HomePin.playlist(playlist.id)
                let isPinned = HomePinStore.shared.isPinned(pin)
                Button {
                    HomePinStore.shared.toggle(pin)
                } label: {
                    Label(
                        isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                        systemImage: isPinned ? "pin.slash" : "pin"
                    )
                }
                Divider()
            }
            if canEditContent {
                Button("Add Songs", systemImage: "plus", action: onAddSongs)
                Button(action: onEnterEditMode) {
                    Label(String(localized: "Edit"), systemImage: "arrow.up.arrow.down")
                }
                .disabled(playlist.tracks.isEmpty)
            }
            Button(action: onRename) {
                Label(String(localized: "Rename"), systemImage: Icons.edit)
            }
            Button(role: .destructive, action: onDelete) {
                Label(String(localized: "Delete"), systemImage: Icons.trash)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(String(localized: "Playlist menu"))
    }
}

/// A track whose audio file is gone from disk. Rendered in place of TrackRow,
/// dimmed and inert, so the playlist keeps its order and the row still names
/// the track. Returns to a normal TrackRow once the file is back.
struct MissingTrackRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                Image(systemName: Icons.questionmarkCircle)
                    .font(.body)
                    .foregroundColor(.secondary)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body)
                    .lineLimit(1)
                Text(String(localized: "File not found"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .opacity(0.5)

            Spacer(minLength: 8)
        }
    }
}

struct PlaylistDialogsModifier: ViewModifier {
    let playlistID: UUID
    let playlist: Playlist?
    let playlistManager: PlaylistManager
    @Binding var dialog: PlaylistDialog
    let onDeleted: () -> Void

    private var isShowingAddSongs: Binding<Bool> {
        Binding(
            get: { dialog == .addSongs },
            set: { if $0 { dialog = .addSongs } else if dialog == .addSongs { dialog = .none } }
        )
    }

    private var isShowingRenameAlert: Binding<Bool> {
        Binding(
            get: {
                if case .rename = dialog { return true }
                return false
            },
            set: { if !$0, case .rename = dialog { dialog = .none } }
        )
    }

    private var renameText: Binding<String> {
        Binding(
            get: {
                if case .rename(let name) = dialog { return name }
                return ""
            },
            set: { if case .rename = dialog { dialog = .rename($0) } }
        )
    }

    private var isShowingDeleteConfirmation: Binding<Bool> {
        Binding(
            get: { dialog == .deleteConfirmation },
            set: {
                if $0 { dialog = .deleteConfirmation } else if dialog == .deleteConfirmation { dialog = .none }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert(String(localized: "Rename Playlist"), isPresented: isShowingRenameAlert) {
                TextField(String(localized: "Playlist Name"), text: renameText)
                Button(String(localized: "Cancel"), role: .cancel) { dialog = .none }
                Button(String(localized: "Rename")) {
                    let trimmed = renameText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let playlist, !trimmed.isEmpty {
                        playlistManager.renamePlaylist(playlist, newName: trimmed)
                    }
                    dialog = .none
                }
                .disabled(renameText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert(String(localized: "Delete Playlist"), isPresented: isShowingDeleteConfirmation) {
                Button(String(localized: "Cancel"), role: .cancel) { dialog = .none }
                Button(String(localized: "Delete"), role: .destructive) {
                    if let playlist {
                        playlistManager.deletePlaylist(playlist)
                        onDeleted()
                    }
                }
            } message: {
                if let playlist {
                    Text(String(localized: "Are you sure you want to delete \"\(PlaylistDisplay.name(for: playlist))\"?"))
                }
            }
            .sheet(isPresented: isShowingAddSongs) {
                AddSongsSheet(playlistID: playlistID, playlistManager: playlistManager)
            }
    }
}

struct PlaylistSurfaceModifier: ViewModifier {
    let isFavorites: Bool
    let tint: Color?
    let scroll: FavoritesHeroScroll

    func body(content: Content) -> some View {
        if isFavorites {
            content.favoritesPageSurface(scroll: scroll)
        } else {
            content.detailPageWash(tint)
        }
    }
}
