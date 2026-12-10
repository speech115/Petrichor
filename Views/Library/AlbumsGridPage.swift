import SwiftUI

/// Albums in the library, as the Music app's: a grid of covers with the title
/// and artist under each, "Albums" as the window title, a sort menu and a find
/// field in the toolbar. A cover opens the album's page.
struct AlbumsGridPage: View {
    @EnvironmentObject var libraryManager: LibraryManager

    let onOpen: (AlbumEntity) -> Void

    @MainActor private static var lastSortKey: SortKey?
    @MainActor private static var lastDisplayedAlbums: [AlbumEntity] = []

    @AppStorage("albumsGridSort")
    private var sort: Sort = .title
    @State private var searchText = ""
    @State private var displayedAlbums: [AlbumEntity] = AlbumsGridPage.lastDisplayedAlbums

    enum Sort: String, CaseIterable {
        case title, artist, year

        var label: String {
            switch self {
            case .title: String(localized: "Title")
            case .artist: String(localized: "Artist")
            case .year: String(localized: "Year")
            }
        }
    }

    /// The Music app's grid: 224 pt covers 20 pt apart, rows 296 pt apart,
    /// covers 35 pt from the sidebar and 30 pt from the right edge (the
    /// Music app's tiles are 234 pt with the cover 5 pt inside).
    private static let coverSize: CGFloat = 224
    private static let columns = [
        GridItem(.adaptive(minimum: coverSize, maximum: coverSize), spacing: 20, alignment: .top)
    ]

    private struct SortKey: Equatable {
        let entitiesRevision: Int
        let sort: Sort
        let searchText: String
    }

    private static func computeAlbums(
        from entities: [AlbumEntity],
        sort: Sort,
        searchText: String
    ) -> [AlbumEntity] {
        let found = searchText.isEmpty
            ? entities
            : entities.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || ($0.artistName ?? "").localizedCaseInsensitiveContains(searchText)
            }
        switch sort {
        case .title:
            return found.sorted { Self.sortKey($0.name).localizedStandardCompare(Self.sortKey($1.name)) == .orderedAscending }
        case .artist:
            return found.sorted {
                Self.sortKey($0.artistName ?? "").localizedStandardCompare(Self.sortKey($1.artistName ?? "")) == .orderedAscending
            }
        case .year:
            return found.sorted { ($0.year ?? "") > ($1.year ?? "") }
        }
    }

    /// The Music app sorts past a leading English article: "The Alchemist"
    /// files under A.
    private static func sortKey(_ name: String) -> String {
        for article in ["The ", "A ", "An "] where name.count > article.count
            && name.prefix(article.count).caseInsensitiveCompare(article) == .orderedSame {
            return String(name.dropFirst(article.count))
        }
        return name
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 33) {
                ForEach(displayedAlbums) { album in
                    EntityTile(
                        entity: album,
                        subtitle: album.artistName,
                        size: Self.coverSize,
                        titleWeight: .regular
                    ) { onOpen(album) }
                }
            }
            .padding(.leading, 35)
            .padding(.trailing, 30)
            .padding(.top, 30)
            .padding(.bottom, PlayerView.reservedHeight)
        }
        .task(id: SortKey(
            entitiesRevision: libraryManager.entitiesRevision,
            sort: sort,
            searchText: searchText
        )) {
            let key = SortKey(
                entitiesRevision: libraryManager.entitiesRevision,
                sort: sort,
                searchText: searchText
            )
            if Self.lastSortKey == key {
                displayedAlbums = Self.lastDisplayedAlbums
                return
            }
            let entities = libraryManager.albumEntities
            let currentSort = sort
            let query = searchText
            let computed = await Task.detached(priority: .userInitiated) {
                Self.computeAlbums(from: entities, sort: currentSort, searchText: query)
            }.value
            guard !Task.isCancelled else { return }
            Self.lastSortKey = key
            Self.lastDisplayedAlbums = computed
            displayedAlbums = computed
        }
        .overlay {
            if displayedAlbums.isEmpty, !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .toolbar {
            // The window title, as the Music app's: plain text left in the toolbar.
            ToolbarItem(placement: .navigation) {
                Text(LibraryFilterType.albums.pluralDisplayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort by", systemImage: "line.3.horizontal.decrease")
                }
                .menuIndicator(.hidden)
                .help("Sort by")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .automatic) {
                SearchInputField(
                    text: $searchText,
                    placeholder: String(localized: "Find in Albums"),
                    fontSize: 13,
                    controlSize: .large
                )
                .frame(width: 327)
            }
        }
    }
}
