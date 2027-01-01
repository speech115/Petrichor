//
// SearchResultsSections (iOS)
//
// Search results list, recent searches, empty states, and entity rows
// extracted from SearchView.
//

import SwiftUI

extension SearchView {
    var resultsList: some View {
        List {
            if trimmedQuery.isEmpty {
                libraryShortcutsSection
                recentSearchesSection
            }
            topResultSection
            tracksSection
            artistsSection
            albumsSection
        }
        .listStyle(.plain)
        .overlay {
            if !trimmedQuery.isEmpty, !hasResults {
                emptyState
            }
        }
    }

    private var libraryShortcutsSection: some View {
        Section("Library") {
            NavigationLink(value: LibraryDestination.allTracks) {
                Label("All Music", systemImage: "music.note")
            }
            .accessibilityIdentifier("library.allMusic")
            NavigationLink(value: LibraryDestination.category(.albums)) {
                Label("Albums", systemImage: "square.stack")
            }
            NavigationLink(value: LibraryDestination.category(.artists)) {
                Label("Artists", systemImage: "person.2")
            }
        }
    }

    @ViewBuilder private var recentSearchesSection: some View {
        if !recentSearches.isEmpty {
            Section {
                ForEach(recentSearches, id: \.self) { text in
                    Button {
                        query = text
                    } label: {
                        Label {
                            Text(text).foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            forgetRecentSearch(text)
                        } label: {
                            Label(String(localized: "Delete"), systemImage: Icons.trash)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Recent Searches")
                    Spacer()
                    Button("Clear") { recentSearchesRaw = "" }
                        .textCase(nil)
                }
            }
        }
    }

    @ViewBuilder private var topResultSection: some View {
        if let topArtist {
            Section("Top Result") { artistRow(topArtist, isTopResult: true) }
        } else if let topAlbum {
            Section("Top Result") { albumRow(topAlbum, isTopResult: true) }
        } else if let topTrack {
            Section("Top Result") { topResultRow(topTrack) }
        }
    }

    @ViewBuilder private var tracksSection: some View {
        if scope == .all || scope == .songs, !remainingTracks.isEmpty {
            Section(String(localized: "Tracks")) {
                ForEach(remainingTracks) { track in
                    TrackRow(
                        track: track,
                        onPlay: { play(track) },
                        playlistManager: playlistManager,
                        libraryManager: libraryManager,
                        playbackManager: playbackManager
                    )
                    .equatable()
                    .songRowListStyle()
                }
            }
        }
    }

    @ViewBuilder private var artistsSection: some View {
        if scope == .all || scope == .artists, !remainingArtists.isEmpty {
            Section(LibraryFilterType.artists.pluralDisplayName) {
                ForEach(remainingArtists) { artist in
                    artistRow(artist)
                }
            }
        }
    }

    @ViewBuilder private var albumsSection: some View {
        if scope == .all || scope == .albums, !remainingAlbums.isEmpty {
            Section(LibraryFilterType.albums.pluralDisplayName) {
                ForEach(remainingAlbums) { album in
                    albumRow(album)
                }
            }
        }
    }

    private var remainingTracks: [Track] {
        let topID = topTrack?.id
        return trackResults.filter { $0.id != topID }
    }

    private var remainingArtists: [ArtistEntity] {
        let topID = topArtist?.id
        return artistResults.filter { $0.id != topID }
    }

    private var remainingAlbums: [AlbumEntity] {
        let topID = topAlbum?.id
        return albumResults.filter { $0.id != topID }
    }

    @ViewBuilder private var emptyState: some View {
        if !isSearching {
            ContentUnavailableView(
                String(localized: "Keep Typing"),
                systemImage: Icons.magnifyingGlass,
                description: Text(String(localized: "Enter at least two characters to search your library."))
            )
        } else {
            ContentUnavailableView.search(text: trimmedQuery)
        }
    }

    private func topResultRow(_ track: Track) -> some View {
        Button {
            play(track)
        } label: {
            HStack(spacing: 12) {
                topResultArtwork(track)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(track.displayArtist)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: playlistManager.isCurrent(track) && playbackManager.isPlaying ? Icons.pauseFill : Icons.playFill)
                    .font(.body)
                    .foregroundColor(playlistManager.isCurrent(track) ? .accentColor : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func topResultArtwork(_ track: Track) -> some View {
        ArtworkTile(
            data: track.displayArtwork,
            cacheKey: ArtworkDataLoader.cacheKey(albumId: track.albumId, trackId: track.trackId),
            cornerRadius: 8,
            iconSize: 20,
            loader: track.trackId.flatMap { trackId in
                ArtworkDataLoader.trackListArtwork(
                    database: libraryManager.databaseManager,
                    albumId: track.albumId,
                    trackId: trackId,
                    hasDisplayArtwork: track.displayArtwork != nil
                )
            }
        )
        .frame(width: 56, height: 56)
    }

    /// The top result has no section naming its kind, so its subtitle
    /// starts with it, as in Apple Music: "Artist · 12 songs".
    private func artistRow(_ artist: ArtistEntity, isTopResult: Bool = false) -> some View {
        NavigationLink(value: LibraryDestination.artist(name: artist.name)) {
            entityRow(
                title: artist.displayName,
                subtitle: isTopResult
                    ? [String(localized: "Artist"), artist.subtitle].compactMap(\.self).joined(separator: " · ")
                    : artist.subtitle,
                artworkData: artist.displayArtwork,
                cacheKey: ArtworkCacheKey.artist(artist.name),
                icon: LibraryFilterType.artists.icon,
                isCircular: true,
                loader: artistArtworkLoader(for: artist.name)
            )
        }
        .buttonStyle(.plain)
    }

    private func albumRow(_ album: AlbumEntity, isTopResult: Bool = false) -> some View {
        NavigationLink(value: LibraryDestination.album(album)) {
            entityRow(
                title: album.displayName,
                subtitle: isTopResult
                    ? [String(localized: "Album"), album.artistName ?? album.subtitle].compactMap(\.self).joined(separator: " · ")
                    : album.artistName ?? album.subtitle,
                artworkData: album.displayArtwork,
                cacheKey: album.albumId.map(ArtworkCacheKey.album),
                icon: LibraryFilterType.albums.icon,
                loader: albumArtworkLoader(for: album.albumId)
            )
            // On the label, not the link: on the link matchedTransitionSource
            // swallows the tap and the row stops navigating.
            .detailZoomSource(.album(album.id), in: zoomNamespace, cornerRadius: 6)
        }
        .buttonStyle(.plain)
    }

    private func entityRow(
        title: String,
        subtitle: String?,
        artworkData: Data?,
        cacheKey: String?,
        icon: String,
        isCircular: Bool = false,
        loader: ArtworkDataLoader?
    ) -> some View {
        HStack(spacing: 12) {
            ArtworkTile(
                data: artworkData,
                cacheKey: cacheKey,
                // Artists are people: round, as everywhere in Apple Music.
                cornerRadius: isCircular ? 22 : 6,
                placeholderIcon: icon,
                loader: loader
            )
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
    }

    private func play(_ track: Track) {
        playlistManager.play(track, source: .library(context: trackResults))
    }

    private func artistArtworkLoader(for name: String) -> ArtworkDataLoader {
        let database = libraryManager.databaseManager
        return ArtworkDataLoader { database.getArtistArtworkThumbnail(name: name) }
    }

    private func albumArtworkLoader(for albumId: Int64?) -> ArtworkDataLoader? {
        guard let albumId else { return nil }
        let database = libraryManager.databaseManager
        return ArtworkDataLoader { database.getAlbumArtworkThumbnail(albumId: albumId) }
    }
}
