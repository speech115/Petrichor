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

// MARK: - Top Picks Editorial Cards

struct HomeTopPickItem: Identifiable {
    enum ArtworkKind {
        case album(AlbumEntity)
        case mosaic([Data])
    }

    let id: String
    let eyebrow: String
    let title: String
    let subtitle: String
    let artwork: ArtworkKind
    let destination: LibraryDestination?
    let zoomID: DetailZoomID?
    let onPlay: () -> Void
}

struct HomeTopPicksShelf: View {
    let items: [HomeTopPickItem]
    let zoomNamespace: Namespace.ID

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    private static let cardWidth: CGFloat = 196
    private static let cornerRadius: CGFloat = 14
    private var lineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: String(localized: "Top Picks"))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        topPickCard(item)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    @ViewBuilder
    private func topPickCard(_ item: HomeTopPickItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.eyebrow)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.72))
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)

            cardBody(item)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 6)
        }
        .frame(width: Self.cardWidth, alignment: .leading)
    }

    @ViewBuilder
    private func cardBody(_ item: HomeTopPickItem) -> some View {
        let artworkWithPlay = ZStack(alignment: .bottomTrailing) {
            if let destination = item.destination {
                NavigationLink(value: destination) {
                    cardArtwork(item)
                        .frame(width: Self.cardWidth, height: Self.cardWidth)
                        .modifier(OptionalZoomSource(zoomID: item.zoomID, namespace: zoomNamespace, cornerRadius: 0))
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)
            } else {
                Button(action: item.onPlay) {
                    cardArtwork(item)
                        .frame(width: Self.cardWidth, height: Self.cardWidth)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)
            }

            Button(action: item.onPlay) {
                Image(systemName: Icons.playFill)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityLabel(String(localized: "Play \(item.title)"))
            .padding(10)
        }

        VStack(spacing: 0) {
            artworkWithPlay
            if let destination = item.destination {
                NavigationLink(value: destination) {
                    cardFooter(item)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: item.onPlay) {
                    cardFooter(item)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func cardArtwork(_ item: HomeTopPickItem) -> some View {
        switch item.artwork {
        case .album(let album):
            ArtworkTile(
                data: album.displayArtwork,
                cacheKey: album.albumId.map(ArtworkCacheKey.album),
                cornerRadius: 0,
                iconSize: 44,
                maxPixelSize: 480
            )
        case .mosaic(let covers):
            ArtworkMosaic(covers: covers, cornerRadius: 0)
        }
    }

    /// Solid deep charcoal footer guarantees WCAG AA (>12:1) text contrast
    /// regardless of the cover's dominant brightness.
    private func cardFooter(_ item: HomeTopPickItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.headline)
                .foregroundStyle(Color.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.subtitle)
                .font(.footnote)
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.cardWidth, alignment: .leading)
        .frame(minHeight: 58, alignment: .leading)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .accessibilityElement(children: .combine)
    }
}

private struct OptionalZoomSource: ViewModifier {
    let zoomID: DetailZoomID?
    let namespace: Namespace.ID
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let zoomID {
            content.detailZoomSource(zoomID, in: namespace, cornerRadius: cornerRadius)
        } else {
            content
        }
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
        let pin = HomePin.artist(artist.name)
        let isPinned = HomePinStore.shared.isPinned(pin)

        return VStack(spacing: 8) {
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
                Text(artist.name.artistInitials)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .accessibilityHidden(true)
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
        let pin = HomePin.playlist(playlist.id)
        let isPinned = HomePinStore.shared.isPinned(pin)

        return NavigationLink(value: LibraryDestination.playlist(playlist.id)) {
            VStack(alignment: .leading, spacing: 6) {
                PlaylistArtworkView(
                    playlist: playlist,
                    tracks: previews[playlist.id] ?? playlist.tracks,
                    cornerRadius: 10,
                    iconSize: 28
                )
                .frame(width: Self.cardSide, height: Self.cardSide)
                .detailZoomSource(.playlist(playlist.id), in: zoomNamespace, cornerRadius: 10)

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
            .frame(width: Self.cardSide, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HomeTilePressStyle())
        .contextMenu {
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
}
