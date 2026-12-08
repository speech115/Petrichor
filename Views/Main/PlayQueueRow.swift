import SwiftUI
import UniformTypeIdentifiers

// MARK: - Queue Row Component

struct PlayQueueRow: View {
    let track: Track
    let position: Int
    let isCurrentTrack: Bool
    let isPlaying: Bool
    let playlistManager: PlaylistManager
    let isLastItem: Bool
    var accentColor: Color = .accentColor
    var primaryTextColor: Color = .primary
    var secondaryTextColor: Color = .secondary
    var scale: CGFloat = 1

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10 * scale) {
            QueueArtwork(track: track, size: 32 * scale)
            trackInfo
            Spacer(minLength: 4)
            moreMenu
        }
        .padding(.horizontal, 10 * scale)
        // 48 pt rows around a 32 pt cover, as the Music app's queue.
        .padding(.vertical, 8 * scale)
        .background(rowBackground)
        .contentShape(Rectangle())
        // Played songs stay in the list, dimmed, as the Music app shows history.
        .opacity(isPlayed ? 0.5 : 1)
        // The line starts at the text, past the artwork, as in the Music app.
        .overlay(
            isLastItem ? nil : Rectangle()
                .frame(height: 0.5)
                .foregroundColor(Color.secondary.opacity(0.3))
                .padding(.leading, (10 + 32 + 10) * scale)
                .padding(.trailing, 10 * scale),
            alignment: .bottom
        )
        .onHover { hovering in
            if hovering != isHovered {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }
        }
        .onTapGesture(count: 2) { handleDoubleClick() }
    }

    private var isPlayed: Bool {
        position < playlistManager.currentQueueIndex
    }

    /// Title over "Artist — Album", as the Music app's queue rows.
    private var trackInfo: some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            HStack(spacing: 5 * scale) {
                if isCurrentTrack {
                    Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                        .font(.system(size: 10 * scale))
                        .foregroundStyle(accentColor)
                        .help(isPlaying ? String(localized: "Playing") : String(localized: "Paused"))
                }
                Text(track.title)
                    .font(.system(size: 13 * scale, weight: isCurrentTrack ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundColor(primaryTextColor)
            }

            Text([track.displayArtist, track.displayAlbum].filter { !$0.isEmpty }.joined(separator: " — "))
                .font(.system(size: 11 * scale))
                .lineLimit(1)
                .foregroundColor(secondaryTextColor)
        }
    }

    private var moreMenu: some View {
        Menu {
            if !isCurrentTrack {
                Button("Play", systemImage: Icons.playFill) {
                    playlistManager.playFromQueue(at: position)
                }
                Button("Remove from queue", systemImage: "minus.circle") {
                    playlistManager.removeFromQueue(at: position)
                }
                Divider()
            }
            TrackContextMenuContent(
                items: TrackContextMenu.createMenuItems(
                    for: [track],
                    playlistManager: playlistManager,
                    currentContext: .library
                )
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(primaryTextColor)
                .frame(width: 22 * scale, height: 22 * scale)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }

    private var rowBackground: some View {
        ZStack {
            if isCurrentTrack {
                primaryTextColor.opacity(0.1)
            } else if isHovered {
                primaryTextColor.opacity(0.05)
            } else {
                Color.clear
            }
        }
        .cornerRadius(6)
    }

    private func handleDoubleClick() {
        if !isCurrentTrack {
            playlistManager.playFromQueue(at: position)
        }
    }
}

// MARK: - Artwork

/// A queue row's cover, from the same cache as the song lists, loaded from the
/// library when the track arrived without one.
struct QueueArtwork: View {
    let track: Track
    let size: CGFloat

    @EnvironmentObject var libraryManager: LibraryManager
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.secondary.opacity(0.2))
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: Icons.musicNote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .task(id: track.id) {
            if let cached = TrackArtworkCache.shared.getCachedImage(for: track) {
                image = cached
                return
            }
            let database = libraryManager.databaseManager
            let albumId = track.albumId
            let trackId = track.trackId
            image = await TrackArtworkCache.shared.loadImage(for: track) {
                database.getArtworkData(albumId: albumId, trackId: trackId)
            }
        }
    }
}

// MARK: - Drag and Drop Delegate

struct QueueDropDelegate: DropDelegate {
    let destinationIndex: Int
    @Binding var draggedIndex: Int?
    let playlistManager: PlaylistManager

    func performDrop(info: DropInfo) -> Bool {
        draggedIndex = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let from = draggedIndex, from != destinationIndex else { return }
        withAnimation(.default) {
            playlistManager.moveInQueue(from: from, to: destinationIndex)
        }
        draggedIndex = destinationIndex
    }
}
