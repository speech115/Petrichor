//
// SearchView (iOS)
//
// The Search tab: one query, results grouped by type — tracks, artists,
// albums. Tracks reuse the shared TrackRow; artist and album rows get their
// page navigation. An empty query offers the library catalogs;
// a query without matches falls back to the system
// "No Results for ..." state.
//
// Tracks come from the FTS5-backed `LibraryManager.search(query:)`; artists
// and albums are filtered in memory from the cached entity lists, which are
// small next to 2829 tracks. The query and its results are this tab's own
// state, so they survive tab switches and trips out of the app, as in Apple
// Music. Each keystroke runs the FTS search off the main thread, so typing
// never blocks the main actor.
//

import SwiftUI
import UIKit

enum SearchScope: String, CaseIterable {
    case all, songs, albums, artists

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .songs: String(localized: "Songs")
        case .albums: String(localized: "Albums")
        case .artists: String(localized: "Artists")
        }
    }
}

struct SearchView: View {
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    @Binding var showingSettings: Bool
    /// Bumped by the tab bar when Search is tapped while already open; each
    /// bump puts the keyboard back up without clearing what was typed.
    let focusRequest: Int

    @EnvironmentObject var libraryManager: LibraryManager

    /// Newline-joined, newest first. Queries never contain a newline: the
    /// search field is single-line.
    @AppStorage("recentSearches")
    var recentSearchesRaw = ""
    @State private var isTabVisible = false
    @State var query = ""
    @State private var foundTracks: [Track] = []
    @State private var foundArtists: [ArtistEntity] = []
    @State private var foundAlbums: [AlbumEntity] = []
    @State private var isSearchPresented = false
    @State var scope = SearchScope.all
    @FocusState private var isSearchFieldFocused: Bool
    @Namespace var zoomNamespace

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// FTS5 requires at least two characters (LibrarySearch); artists and
    /// albums apply the same threshold so all sections agree.
    var isSearching: Bool {
        trimmedQuery.count >= 2
    }

    var trackResults: [Track] {
        isSearching ? foundTracks : []
    }

    var artistResults: [ArtistEntity] {
        isSearching ? foundArtists : []
    }

    var albumResults: [AlbumEntity] {
        isSearching ? foundAlbums : []
    }

    var hasResults: Bool {
        switch scope {
        case .all: !trackResults.isEmpty || !artistResults.isEmpty || !albumResults.isEmpty
        case .songs: !trackResults.isEmpty
        case .albums: !albumResults.isEmpty
        case .artists: !artistResults.isEmpty
        }
    }

    /// An artist whose name is the query, or starts with it ("salu" finds
    /// SALUKI), leads the results as in Apple Music; the one with more songs
    /// wins a tie. `localizedStandardCompare` is not used here: its forced
    /// ordering tells "Saluki" from "SALUKI".
    var topArtist: ArtistEntity? {
        guard scope == .all else { return nil }
        return artistResults.first { matches($0.name, exactly: true) }
            ?? artistResults
                .filter { matches($0.name, exactly: false) }
                .max { $0.trackCount < $1.trackCount }
    }

    var topAlbum: AlbumEntity? {
        guard scope == .all, topArtist == nil else { return nil }
        return albumResults.first { matches($0.name, exactly: true) }
    }

    private func matches(_ name: String, exactly: Bool) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return exactly
            ? name.compare(trimmedQuery, options: options) == .orderedSame
            : name.range(of: trimmedQuery, options: options.union(.anchored)) != nil
    }

    var topTrack: Track? {
        guard scope == .all, topArtist == nil, topAlbum == nil else { return nil }
        return trackResults.first { $0.title.localizedCaseInsensitiveContains(trimmedQuery) } ?? trackResults.first
    }

    var body: some View {
        NavigationStack {
            resultsList
                .searchable(
                    text: $query,
                    isPresented: $isSearchPresented,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: String(localized: "Search Library")
                )
                // The system scope bar under the field, as in Apple Music's
                // search: it appears with the first character typed.
                .searchScopes($scope, activation: .onTextEntry) {
                    ForEach(SearchScope.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .dismissKeyboardOnTap(isActive: isTabVisible) { isSearchFieldFocused = false }
                .onAppear { isTabVisible = true }
                .onDisappear { isTabVisible = false }
                .searchFocused($isSearchFieldFocused)
                .searchToolbarBehavior(.minimize)
                .autocorrectionDisabled()
                .rootTitle(String(localized: "Search"))
                .toolbar {
                    SettingsToolbarItem(showingSettings: $showingSettings)
                }
                .navigationDestination(for: LibraryDestination.self) { destination in
                    switch destination {
                    case .artist(let name):
                        ArtistPage(artistName: name, zoomNamespace: zoomNamespace)
                    case .album(let album):
                        AlbumPage(album: album, zoomNamespace: zoomNamespace)
                            .detailZoomDestination(.album(album.id), in: zoomNamespace)
                    case .category(let filterType):
                        CategoryItemsView(filterType: filterType, zoomNamespace: zoomNamespace)
                    case .allTracks:
                        TrackListView(filterItem: nil)
                    case .tracks(let item):
                        TrackListView(filterItem: item)
                    case .playlist:
                        EmptyView()
                    }
                }
                .onChange(of: focusRequest) { _, _ in
                    isSearchFieldFocused = true
                }
                .onSubmit(of: .search) { rememberQuery() }
                // A library reload re-runs the query, so the results follow
                // rescans and the hide-duplicates setting. Artists and albums
                // filter off the main thread once per query instead of inside
                // SwiftUI body evaluations.
                .task(id: "\(libraryManager.libraryRevision)-\(query)") {
                    let needle = trimmedQuery
                    guard needle.count >= 2 else {
                        foundTracks = []
                        foundArtists = []
                        foundAlbums = []
                        return
                    }
                    let artists = libraryManager.artistEntities
                    let albums = libraryManager.albumEntities
                    async let tracksTask = libraryManager.search(query: query)
                    async let entitiesTask: ([ArtistEntity], [AlbumEntity]) = Task.detached(priority: .userInitiated) {
                        let matchedArtists = artists.filter { $0.name.localizedCaseInsensitiveContains(needle) }
                        let matchedAlbums = albums.filter { $0.name.localizedCaseInsensitiveContains(needle) }
                        return (matchedArtists, matchedAlbums)
                    }.value
                    let (results, (matchedArtists, matchedAlbums)) = await (tracksTask, entitiesTask)
                    guard !Task.isCancelled else { return }
                    foundTracks = LibrarySearch.collapsingRepeatedSongs(results)
                    foundArtists = matchedArtists
                    foundAlbums = matchedAlbums
                    // A query that stood still for a moment and found something
                    // is one worth coming back to; keystrokes on the way there
                    // are not, and `remember` folds them into it.
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    rememberQuery()
                }
        }
    }

    // MARK: - Recent Searches

    private static let recentSearchLimit = 8

    var recentSearches: [String] {
        recentSearchesRaw.split(separator: "\n").map(String.init)
    }

    /// Stores the current query when it found something. Older entries the new
    /// one extends ("10" before "104") or repeats are dropped.
    private func rememberQuery() {
        guard isSearching, hasResults else { return }
        let kept = recentSearches.filter {
            !trimmedQuery.localizedCaseInsensitiveContains($0)
        }
        let updated = ([trimmedQuery] + kept)
            .prefix(Self.recentSearchLimit)
            .joined(separator: "\n")
        if updated != recentSearchesRaw { recentSearchesRaw = updated }
    }

    func forgetRecentSearch(_ text: String) {
        recentSearchesRaw = recentSearches.filter { $0 != text }.joined(separator: "\n")
    }
}
