//
//  HomeTabComponents.swift
//  Petrichor
//
//  Pinned section tiles, playlist shelf host, and CreatePlaylistSheet for HomeTabView.
//

import SwiftUI

struct HomePinnedSection: View {
    private static let favoritesTileSide: CGFloat = 132
    private static let favoritesCornerRadius: CGFloat = 12

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    let pinStore: HomePinStore
    let favorites: Playlist?
    let playlists: [Playlist]
    let albums: [AlbumEntity]
    let artists: [ArtistEntity]
    let zoomNamespace: Namespace.ID

    var body: some View {
        let userPins = resolvedUserPins
        if userPins.isEmpty {
            if let favorites {
                favoritesSoloTile(favorites)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: String(localized: "Pinned"))

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    alignment: .leading,
                    spacing: 16
                ) {
                    if let favorites {
                        favoritesGridTile(favorites)
                    }
                    ForEach(userPins) { item in
                        userPinnedTile(item)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var pinLineLimit: Int? {
        dynamicTypeSize.isAccessibilitySize ? nil : 2
    }

    private func favoritesSoloTile(_ favorites: Playlist) -> some View {
        VStack(spacing: 8) {
            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                PlaylistCoverView(cover: .appleFavorites, cornerRadius: Self.favoritesCornerRadius)
                    .frame(width: Self.favoritesTileSide, height: Self.favoritesTileSide)
                    .detailZoomSource(.playlist(favorites.id), in: zoomNamespace, cornerRadius: Self.favoritesCornerRadius)
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityHidden(true)

            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                Text(DefaultPlaylists.displayName(for: favorites))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: Self.favoritesTileSide, minHeight: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(TrackCountText.songs(favorites.trackCount))
            .accessibilityIdentifier("home.favorites")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
    }

    private func favoritesGridTile(_ favorites: Playlist) -> some View {
        VStack(spacing: 6) {
            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                PlaylistCoverView(cover: .appleFavorites, cornerRadius: Self.favoritesCornerRadius)
                    .aspectRatio(1, contentMode: .fit)
                    .detailZoomSource(.playlist(favorites.id), in: zoomNamespace, cornerRadius: Self.favoritesCornerRadius)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityHidden(true)

            NavigationLink(value: LibraryDestination.playlist(favorites.id)) {
                Text(DefaultPlaylists.displayName(for: favorites))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(pinLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(TrackCountText.songs(favorites.trackCount))
            .accessibilityIdentifier("home.favorites")
        }
    }

    private enum ResolvedPin: Identifiable {
        case playlist(Playlist)
        case album(AlbumEntity)
        case artist(ArtistEntity)

        var id: String { pin.id }

        var pin: HomePin {
            switch self {
            case .playlist(let playlist): .playlist(playlist.id)
            case .album(let album): .album(album.albumId ?? 0)
            case .artist(let artist): .artist(artist.name)
            }
        }
    }

    private var resolvedUserPins: [ResolvedPin] {
        guard !pinStore.items.isEmpty else { return [] }
        let playlistsByID = Dictionary(uniqueKeysWithValues: playlists.map { ($0.id, $0) })
        let albumsByID = Dictionary(
            albums.compactMap { album in album.albumId.map { ($0, album) } }
        ) { first, _ in first }
        let artistsByName = Dictionary(uniqueKeysWithValues: artists.map { ($0.name, $0) })

        return pinStore.items.compactMap { pin in
            switch pin {
            case .playlist(let id):
                guard let playlist = playlistsByID[id], playlist.name != DefaultPlaylists.favorites else { return nil }
                return .playlist(playlist)
            case .album(let id):
                guard let album = albumsByID[id] else { return nil }
                return .album(album)
            case .artist(let name):
                guard let artist = artistsByName[name] else { return nil }
                return .artist(artist)
            }
        }
    }

    @ViewBuilder
    private func userPinnedTile(_ item: ResolvedPin) -> some View {
        switch item {
        case .playlist(let playlist):
            pinnedPlaylistTile(playlist, pin: item.pin)
        case .album(let album):
            pinnedAlbumTile(album, pin: item.pin)
        case .artist(let artist):
            pinnedArtistTile(artist, pin: item.pin)
        }
    }

    private func pinnedPlaylistTile(_ playlist: Playlist, pin: HomePin) -> some View {
        HomePinnedTileView(
            destination: .playlist(playlist.id),
            title: PlaylistDisplay.name(for: playlist),
            pin: pin,
            pinStore: pinStore
        ) {
            PlaylistArtworkView(
                playlist: playlist,
                tracks: LibraryScreenCache.shared.playlistPreviews[playlist.id] ?? playlist.tracks,
                cornerRadius: 10,
                iconSize: 24
            )
            .detailZoomSource(.playlist(playlist.id), in: zoomNamespace, cornerRadius: 10)
        }
    }

    private func pinnedAlbumTile(_ album: AlbumEntity, pin: HomePin) -> some View {
        HomePinnedTileView(
            destination: .album(album),
            title: album.displayName,
            pin: pin,
            pinStore: pinStore
        ) {
            ArtworkTile(
                data: album.displayArtwork,
                cacheKey: album.albumId.map(ArtworkCacheKey.album),
                cornerRadius: 10,
                iconSize: 24,
                maxPixelSize: RecentAlbumsShelf.artworkPixelSize
            )
            .detailZoomSource(.album(album.id), in: zoomNamespace, cornerRadius: 10)
        }
    }

    private func pinnedArtistTile(_ artist: ArtistEntity, pin: HomePin) -> some View {
        HomePinnedTileView(
            destination: .artist(name: artist.name),
            title: artist.displayName,
            pin: pin,
            pinStore: pinStore
        ) {
            if let data = artist.displayArtwork {
                ArtworkTile(
                    data: data,
                    cacheKey: ArtworkCacheKey.artist(artist.name),
                    cornerRadius: 60,
                    iconSize: 24,
                    maxPixelSize: 240
                )
                .clipShape(Circle())
            } else {
                ZStack {
                    Circle().fill(Color.secondary.opacity(0.14))
                    Image(systemName: "person.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(Color.secondaryText)
                }
            }
        }
    }
}

private struct HomePinnedTileView<Artwork: View>: View {
    let destination: LibraryDestination
    let title: String
    let pin: HomePin
    let pinStore: HomePinStore
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        VStack(spacing: 6) {
            NavigationLink(value: destination) {
                artwork()
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityHidden(true)

            NavigationLink(value: destination) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
            }
            .buttonStyle(.plain)
        }
        .contextMenu {
            Button(role: .destructive) {
                pinStore.remove(pin)
            } label: {
                Label(String(localized: "Unpin from Home"), systemImage: "pin.slash")
            }
        }
    }
}

/// Isolates `LibraryScreenCache.playlistPreviews` observation to the bottom
/// playlists shelf so preview/track-revision updates do not redraw all of Home.
struct HomePlaylistsShelfHost: View {
    let playlists: [Playlist]
    let zoomNamespace: Namespace.ID
    @ObservedObject private var screenCache = LibraryScreenCache.shared

    var body: some View {
        HomePlaylistsShelf(
            playlists: playlists,
            previews: screenCache.playlistPreviews,
            zoomNamespace: zoomNamespace
        )
    }
}
