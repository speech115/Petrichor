//
// HomeShelfViews (iOS)
//
// Compositional Apple Music-style shelves for Home: spring tile press style,
// tall Top Picks editorial cards, circular Favorite Artists shelf, and Your
// Playlists shelf. Every text block stays isolated from artwork for WCAG AA
// contrast auditing.
//

import SwiftUI

/// Subtle tactile press-in matching Apple Music's Home tiles and cards.
struct HomeTilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - Circular Favorite Artists Shelf

struct HomeArtistsShelf: View {
    let artists: [ArtistEntity]

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    private static let avatarSide: CGFloat = 96
    private var lineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: String(localized: "Favorite Artists"))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(artists) { artist in
                        artistTile(artist)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func artistTile(_ artist: ArtistEntity) -> some View {
        VStack(spacing: 8) {
            NavigationLink(value: LibraryDestination.artist(name: artist.name)) {
                artistAvatar(artist)
                    .frame(width: Self.avatarSide, height: Self.avatarSide)
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityHidden(true)

            NavigationLink(value: LibraryDestination.artist(name: artist.name)) {
                Text(artist.displayName)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: Self.avatarSide, alignment: .top)
                    .frame(minHeight: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .contextMenu {
            HomePinContextMenuButton(pin: .artist(artist.name))
        }
    }

    @ViewBuilder
    private func artistAvatar(_ artist: ArtistEntity) -> some View {
        if let data = artist.displayArtwork {
            ArtworkTile(
                data: data,
                cacheKey: ArtworkCacheKey.artist(artist.name),
                cornerRadius: Self.avatarSide / 2,
                iconSize: 32,
                maxPixelSize: 240
            )
            .clipShape(Circle())
        } else {
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.14))
                Image(systemName: "person.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.secondaryText)
            }
        }
    }
}

// MARK: - Playlists Shelf

struct HomePlaylistsShelf: View {
    let playlists: [Playlist]
    let previews: [UUID: [Track]]
    let zoomNamespace: Namespace.ID

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    private static let cardSide: CGFloat = 130
    private var lineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: String(localized: "Your Playlists"))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(playlists) { playlist in
                        playlistTile(playlist)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func playlistTile(_ playlist: Playlist) -> some View {
        NavigationLink(value: LibraryDestination.playlist(playlist.id)) {
            VStack(alignment: .leading, spacing: 6) {
                PlaylistArtworkView(
                    playlist: playlist,
                    tracks: previews[playlist.id] ?? playlist.tracks,
                    cornerRadius: 10,
                    iconSize: 28
                )
                .frame(width: Self.cardSide, height: Self.cardSide)
                .detailZoomSource(.playlist(playlist.id), in: zoomNamespace, cornerRadius: 10)

                playlistTileLabels(playlist)
            }
            .frame(width: Self.cardSide, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeTilePressStyle())
        .contextMenu {
            HomePinContextMenuButton(pin: .playlist(playlist.id))
        }
    }

    private func playlistTileLabels(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(PlaylistDisplay.name(for: playlist))
                .font(.subheadline.weight(.semibold))
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
            Text(TrackCountText.songs(playlist.trackCount))
                .font(.caption)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HomePinContextMenuButton: View {
    let pin: HomePin

    var body: some View {
        let isPinned = HomePinStore.shared.isPinned(pin)
        Button {
            HomePinStore.shared.toggle(pin)
        } label: {
            Label(
                isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                systemImage: isPinned ? "pin.slash" : "pin"
            )
        }
    }
}
