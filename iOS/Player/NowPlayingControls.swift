import SwiftUI
import UIKit

enum NowPlayingPanel: Equatable {
    case artwork
    case queue
    case lyrics
}

struct NowPlayingTitleRow: View {
    let displayedTrack: Track?
    let currentTrack: Track?
    let palette: PlayerPalette
    let isCompact: Bool
    let titleTransition: AnyTransition
    let playlistManager: PlaylistManager
    @Binding var favoriteTaps: Int
    let onNavigate: (LibraryFilterType, String) -> Void

    @ScaledMetric(relativeTo: .subheadline)
    private var chipIconSize: CGFloat = 20

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                // Keep uncapped real text styles without lineLimit so Dynamic Type scales cleanly.
                MarqueeText(text: displayedTrack?.title ?? "", font: isCompact ? .headline : .title2.weight(.bold))
                    .foregroundColor(palette.foreground)
                    .accessibilityIdentifier("NowPlayingTitle")
                Menu {
                    if let track = displayedTrack {
                        ForEach(ArtistParser.parse(
                            track.artist,
                            unknownPlaceholder: LibraryFilterType.artists.unknownPlaceholder,
                            role: LibraryFilterType.artists.artistRole
                        ), id: \.self) { artist in
                            Button(artist) { onNavigate(.artists, artist) }
                        }
                        Button("Show Album") { onNavigate(.albums, track.album) }
                    }
                } label: {
                    MarqueeText(text: displayedTrack?.displayArtist ?? "", font: isCompact ? .subheadline : .title2)
                        .foregroundColor(palette.secondary)
                }
                .accessibilityIdentifier("NowPlayingArtist")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(displayedTrack?.id)
            .transition(titleTransition)
            .titleSwipeNavigation(
                onPrevious: { playlistManager.playPreviousTrack() },
                onNext: { playlistManager.playNextTrack() }
            )

            if let track = currentTrack {
                titleActionButtons(for: track)
            }
        }
    }

    private func titleActionButtons(for track: Track) -> some View {
        HStack(spacing: 0) {
            Button {
                favoriteTaps += 1
                playlistManager.toggleFavorite(for: track)
            } label: {
                chipLabel(icon: track.isFavorite ? Icons.starFill : Icons.star)
                    .symbolEffect(.bounce, value: favoriteTaps)
                    .shadow(color: palette.foreground.opacity(track.isFavorite ? 0.4 : 0), radius: 6)
                    .animation(.easeOut(duration: 0.25), value: track.isFavorite)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Favorite"))
            .accessibilityAddTraits(track.isFavorite ? .isSelected : [])
            .sensoryFeedback(.selection, trigger: favoriteTaps)

            Menu {
                TrackMenuContent(track: track, playlistManager: playlistManager)
            } label: {
                chipLabel(icon: "ellipsis")
            }
            .menuOrder(.fixed)
            .tint(.primary)
            .accessibilityLabel(String(localized: "Track menu"))
        }
        // Overhang trailing hit area so the ellipsis aligns with the scrubber end.
        .padding(.trailing, -12)
    }

    private func chipLabel(icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: min(chipIconSize, 26), weight: .semibold))
            .foregroundColor(palette.foreground)
            .contentTransition(.symbolEffect(.replace.offUp))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

struct NowPlayingVolumeRow: View {
    let palette: PlayerPalette
    let dismissGuard: ZoomDismissGuard

    @ScaledMetric(relativeTo: .caption)
    private var volumeIconSize: CGFloat = 12

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .accessibilityHidden(true)
            SystemVolumeSlider(tint: UIColor.white.withAlphaComponent(0.85))
                .frame(height: 24)
                .blocksZoomDismiss(dismissGuard, id: "volume")
            Image(systemName: "speaker.wave.3.fill")
                .accessibilityHidden(true)
        }
        .font(.system(size: min(volumeIconSize, 16)))
        .foregroundColor(palette.secondary)
    }
}

struct NowPlayingAccessoryRow: View {
    let activePanel: NowPlayingPanel
    let hasTrack: Bool
    let palette: PlayerPalette
    let onTogglePanel: (NowPlayingPanel) -> Void

    @ScaledMetric(relativeTo: .body)
    private var accessoryIconSize: CGFloat = 20

    var body: some View {
        HStack(spacing: 0) {
            accessoryButton(.lyrics, label: String(localized: "Lyrics")) {
                Image(systemName: Icons.lyricsBubble)
            }
            .disabled(!hasTrack)

            AirPlayButton(tint: UIColor.white.withAlphaComponent(0.75))
                .frame(maxWidth: .infinity)
                .frame(height: 44)

            accessoryButton(.queue, label: String(localized: "Queue")) {
                Image(systemName: Icons.queueList)
            }
        }
        .padding(.horizontal, 24)
        .sensoryFeedback(.selection, trigger: activePanel)
    }

    /// Lit while its panel is open: a solid light circle behind a dark glyph.
    private func accessoryButton<Glyph: View>(
        _ panel: NowPlayingPanel,
        label: String,
        @ViewBuilder glyph: () -> Glyph
    ) -> some View {
        let isActive = activePanel == panel
        return Button {
            onTogglePanel(panel)
        } label: {
            glyph()
                .font(.system(size: min(accessoryIconSize, 24)))
                .foregroundColor(isActive ? Color.black.opacity(0.8) : palette.accessory)
                .frame(width: 38, height: 38)
                .background {
                    Circle()
                        .fill(palette.control)
                        .opacity(isActive ? 1 : 0)
                        .scaleEffect(isActive ? 1 : 0.7)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TransportButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
