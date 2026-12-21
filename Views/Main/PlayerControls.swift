import AVKit
import SwiftUI

// MARK: - LCD

/// The middle of the capsule: cover, title with the favorite star, and
/// "artist — album" with each half linking to its page. Equatable so the
/// play/pause and volume re-renders of the capsule leave it alone.
struct PlayerLCD: View, Equatable {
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
                                .accessibilityIdentifier("FloatingPlayerTrackTitle")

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

/// The Music app's AirPlay button: the system route picker. With no player
/// it routes the Mac's audio output, which the Crescendo engine follows, so
/// picking a speaker moves playback there.
struct AirPlayButton: NSViewRepresentable {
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
