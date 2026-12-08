import SwiftUI

/// Search, a sidebar section as in the Music app: native centered toolbar search
/// field, then artists, albums and songs as sections whose "Title ›" header opens
/// every match of that kind. The field edits `LibraryManager.globalSearchText`.
struct SearchPage: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject var playlistManager: PlaylistManager

    enum FieldFocus: Equatable {
        case automatic
        case searchField(UUID)
    }

    /// Transitions to `.searchField` when ⌘F asks for the cursor in the field.
    var fieldFocus: FieldFocus = .automatic
    let onOpen: (any Entity) -> Void

    @State private var selectedTrackID: String?
    @State private var trackTableSortOrder: [KeyPathComparator<Track>] = []
    @State private var isSearchPresented = false
    /// The section whose header was clicked: shown alone with every match.
    @State private var expanded: Section?

    enum Section { case artists, albums, songs }

    /// The Music app's measures: 34 pt page margin, artist circles 151.5 pt,
    /// album tiles 180 pt, song tiles 380 × 56 pt.
    private static let margin: CGFloat = 34
    private static let artistSize: CGFloat = 151.5
    private static let albumSize: CGFloat = 180
    private static let songWidth: CGFloat = 380
    private static let songColumns = [
        GridItem(.adaptive(minimum: songWidth, maximum: songWidth), spacing: 24, alignment: .leading)
    ]
    /// Sections show a shelf's worth; the header opens the rest.
    private static let previewLimit = 20
    private static let songPreviewLimit = 8

    private var query: String {
        libraryManager.globalSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// FTS5 needs at least two characters (LibrarySearch); the sections follow it.
    private var isSearching: Bool { query.count >= 2 }

    private var artists: [ArtistEntity] {
        guard isSearching else { return [] }
        return libraryManager.artistEntities.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var albums: [AlbumEntity] {
        guard isSearching else { return [] }
        return libraryManager.albumEntities.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var tracks: [Track] {
        isSearching ? libraryManager.searchResults : []
    }

    var body: some View {
        let artists = artists
        let albums = albums
        let tracks = tracks

        Group {
            switch expanded {
            case .artists?:
                ScrollView { tileGrid(artists, size: Self.artistSize, header: header(.artists)) }
            case .albums?:
                ScrollView { tileGrid(albums, size: Self.albumSize, header: header(.albums)) }
            case .songs?:
                VStack(alignment: .leading, spacing: 8) {
                    header(.songs).padding(.horizontal, Self.margin)
                    songTable(tracks)
                }
                .padding(.top, 16)
            case nil:
                ScrollView {
                    VStack(alignment: .leading, spacing: 36) {
                        if !artists.isEmpty {
                            shelf(header(.artists)) {
                                ForEach(artists.prefix(Self.previewLimit)) { artist in
                                    EntityTile(entity: artist, subtitle: nil, size: Self.artistSize) { onOpen(artist) }
                                }
                            }
                        }
                        if !albums.isEmpty {
                            shelf(header(.albums)) {
                                ForEach(albums.prefix(Self.previewLimit)) { album in
                                    EntityTile(entity: album, subtitle: album.artistName, size: Self.albumSize) { onOpen(album) }
                                }
                            }
                        }
                        if !tracks.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                header(.songs)
                                LazyVGrid(columns: Self.songColumns, alignment: .leading, spacing: 8) {
                                    ForEach(tracks.prefix(Self.songPreviewLimit)) { track in
                                        SearchSongTile(track: track) { play(track, in: tracks) }
                                    }
                                }
                            }
                            .padding(.horizontal, Self.margin)
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: query) { _, _ in expanded = nil }
        .searchable(
            text: $libraryManager.globalSearchText,
            isPresented: $isSearchPresented,
            placement: .toolbarPrincipal,
            // The Music app's Library scope: "Library" in the field and
            // "Search in Library" under a magnifier until something is typed.
            prompt: Text("Library")
        )
        .onAppear {
            if case .searchField = fieldFocus {
                isSearchPresented = true
            }
        }
        .onChange(of: fieldFocus) { _, newFocus in
            if case .searchField = newFocus {
                isSearchPresented = true
            }
        }
        .overlay {
            if query.isEmpty {
                // The Music app's empty Library search: a large gray magnifier
                // over a 26 pt bold title, larger than `ContentUnavailableView`.
                VStack(spacing: 15) {
                    Image(systemName: Icons.magnifyingGlass)
                        .font(.system(size: 61, weight: .medium))
                    Text("Search in Library")
                        .font(.system(size: 26, weight: .bold))
                }
                .foregroundStyle(.secondary)
            } else if !isSearching {
                ContentUnavailableView(
                    String(localized: "Keep Typing"),
                    systemImage: Icons.magnifyingGlass,
                    description: Text(String(localized: "Enter at least two characters to search your library."))
                )
            } else if artists.isEmpty && albums.isEmpty && tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    // MARK: - Sections

    private func title(of section: Section) -> String {
        switch section {
        case .artists: LibraryFilterType.artists.pluralDisplayName
        case .albums: LibraryFilterType.albums.pluralDisplayName
        case .songs: String(localized: "Songs")
        }
    }

    /// "Artists ›": opens every match of the section; clicked again, goes back.
    private func header(_ section: Section) -> some View {
        Button {
            expanded = expanded == section ? nil : section
        } label: {
            HStack(spacing: 4) {
                Text(title(of: section))
                    .font(.title2.bold())
                Image(systemName: expanded == section ? "chevron.down" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A header and one row of tiles that scrolls out at the window's edge.
    private func shelf<Header: View, Content: View>(
        _ header: Header,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header.padding(.horizontal, Self.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 20) {
                    content()
                }
            }
            .contentMargins(.horizontal, Self.margin, for: .scrollContent)
        }
    }

    private func tileGrid<Item: Entity, Header: View>(
        _ items: [Item],
        size: CGFloat,
        header: Header
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: size, maximum: size), spacing: 20, alignment: .top)],
                alignment: .leading,
                spacing: 24
            ) {
                ForEach(items) { item in
                    EntityTile(
                        entity: item,
                        subtitle: (item as? AlbumEntity)?.artistName,
                        size: size
                    ) { onOpen(item) }
                }
            }
        }
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 16)
    }

    private func songTable(_ tracks: [Track]) -> some View {
        TrackView(
            tracks: tracks,
            selectedTrackID: $selectedTrackID,
            playlistID: nil,
            entityID: nil,
            sortOrder: $trackTableSortOrder,
            onPlayTrack: { track in play(track, in: tracks) },
            contextMenuItems: { track, _ in
                TrackContextMenu.createMenuItems(
                    for: track,
                    playlistManager: playlistManager,
                    currentContext: .library
                )
            }
        )
    }

    private func play(_ track: Track, in tracks: [Track]) {
        playlistManager.playTrack(track, fromTracks: tracks)
        playlistManager.currentQueueSource = .library
    }
}

/// A song in the search results, as the Music app's: favorite star, artwork,
/// title over artist, and "…" with the song's menu. Double-click plays it.
private struct SearchSongTile: View {
    let track: Track
    let onPlay: () -> Void

    @EnvironmentObject var playlistManager: PlaylistManager

    private var menuItems: [ContextMenuItem] {
        TrackContextMenu.createMenuItems(for: track, playlistManager: playlistManager, currentContext: .library)
    }

    var body: some View {
        HStack(spacing: 12) {
            QueueArtwork(track: track, size: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                Text(track.artist)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                ForEach(menuItems, id: \.id) { ContextMenuItemView(item: $0) }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .frame(width: 380, height: 56)
        .overlay(alignment: .leading) {
            if track.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow)
                    .offset(x: -12)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onPlay)
        .contextMenu {
            ForEach(menuItems, id: \.id) { ContextMenuItemView(item: $0) }
        }
    }
}
