import SwiftUI

struct LibrarySidebarView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var selectedFilterType: LibraryFilterType
    @Binding var selectedFilterItem: LibraryFilterItem?
    @Binding var pendingSelection: LibraryFilterRequest?
    @Binding var filteredItems: [LibraryFilterItem]
    @Binding var selectedSidebarItem: LibrarySidebarItem?

    @State private var searchText = ""
    @State private var sortAscending = true
    @State private var sortCache: SortCache?

    private struct SortCache {
        let input: [LibraryFilterItem]
        let sortAscending: Bool
        let filterType: LibraryFilterType
        let output: [LibraryFilterItem]
    }

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                nativeItemsList
                    .safeAreaBar(edge: .top) {
                        headerSection
                    }
            } else {
                VStack(spacing: 0) {
                    headerSection
                    Divider()
                    nativeItemsList
                }
            }
        }
        .onAppear {
            // First update the filtered items
            updateFilteredItems()

            // Then initialize selection after items are available
            DispatchQueue.main.async {
               initializeSelection()
            }
        }
        .onChange(of: searchText) {
            updateFilteredItems()
        }
        .onChange(of: selectedFilterType) { _, newType in
            handleFilterTypeChange(newType)
        }
        .onChange(of: libraryManager.libraryRevision) {
            updateFilteredItems()
        }
        .onChange(of: sortAscending) {
            // Re-sort items when sort order changes
            updateFilteredItems()
        }
        .onChange(of: libraryManager.globalSearchText) { oldValue, newValue in
            Task {
                try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
                await MainActor.run {
                    updateFilteredItems()

                    // Handle transition between search and non-search modes
                    if oldValue.isEmpty && !newValue.isEmpty {
                        // Entering search mode - select "All" item
                        let totalCount = libraryManager.searchResults.count
                        let allItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: totalCount)
                        selectedFilterItem = allItem
                        selectedSidebarItem = LibrarySidebarItem(allItemFor: selectedFilterType, count: totalCount)
                    } else if !oldValue.isEmpty && newValue.isEmpty {
                        // Exiting search mode - select first available item if current selection is "All"
                        if let currentSelection = selectedFilterItem, currentSelection.isAllItem {
                            if !filteredItems.isEmpty {
                                selectedFilterItem = filteredItems.first
                                if let filterItem = selectedFilterItem {
                                    selectedSidebarItem = LibrarySidebarItem(filterItem: filterItem)
                                }
                            } else {
                                selectedFilterItem = nil
                                selectedSidebarItem = nil
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: pendingSelection) { _, request in
            if let request {
                pendingSelection = nil
                
                let allItems = libraryManager.getLibraryFilterItems(for: selectedFilterType)

                let matchingItem = allItems.first { item in
                    if selectedFilterType == .albums, let albumId = request.albumId {
                        return item.albumId == albumId
                    }
                    if selectedFilterType.usesMultiArtistParsing {
                        return ArtistParser.normalizeArtistName(item.name) == ArtistParser.normalizeArtistName(request.value)
                    } else {
                        return item.name == request.value
                    }
                }

                if let item = matchingItem {
                    searchText = item.name
                    selectedFilterItem = item
                    selectedSidebarItem = LibrarySidebarItem(filterItem: item)
                    updateFilteredItems()
                }
            }
        }
        .onChange(of: libraryManager.searchResults) {
            updateFilteredItems()
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
            updateFilteredItems()
        }
    }

    // MARK: - Native List

    private var sidebarItems: [LibrarySidebarItem] {
        var items: [LibrarySidebarItem] = []
        if !libraryManager.globalSearchText.isEmpty {
            items.append(LibrarySidebarItem(allItemFor: selectedFilterType, count: libraryManager.searchResults.count))
        }
        let regular = filteredItems.filter { !isUnknownItem($0) }.map(LibrarySidebarItem.init(filterItem:))
        let unknown = filteredItems.filter { isUnknownItem($0) }.map(LibrarySidebarItem.init(filterItem:))
        items.append(contentsOf: regular)
        items.append(contentsOf: unknown)
        return items
    }

    private var selectedItemID: Binding<UUID?> {
        Binding(
            get: { selectedSidebarItem?.id },
            set: { newID in
                guard let newID, let item = sidebarItems.first(where: { $0.id == newID }) else { return }
                handleItemSelection(item)
            }
        )
    }

    @ViewBuilder private var nativeItemsList: some View {
        let items = sidebarItems
        if items.isEmpty {
            ContentUnavailableView(String(localized: "No Items"), systemImage: "tray")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(items, selection: selectedItemID) { item in
                LibraryBrowserRow(item: item)
                    .tag(item.id)
                    .contextMenu {
                        ForEach(createContextMenuItems(for: item), id: \.id) { menuItem in
                            ContextMenuItemView(item: menuItem)
                        }
                    }
            }
            .listStyle(.sidebar)
            .softTopScrollEdgeEffect()
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        ListHeader {
            // Filter type dropdown - now icons-only
            IconOnlyDropdown(
                items: LibraryFilterType.allCases,
                selection: $selectedFilterType,
                iconProvider: { $0.icon },
                tooltipProvider: { $0.pluralDisplayName }
            )

            // Filter bar
            SearchInputField(
                text: $searchText,
                placeholder: selectedFilterType.filterPlaceholder,
                fontSize: 11
            )

            // Sort button
            Button {
                sortAscending.toggle()
            } label: {
                Image(Icons.sortIcon(for: sortAscending))
                    .renderingMode(.template)
                    .scaleEffect(0.8)
            }
            .buttonStyle(.borderless)
            .hoverEffect(scale: 1.1)
            .help(sortAscending ? String(localized: "Sort descending") : String(localized: "Sort ascending"))
        }
    }

    // MARK: - Helper Methods

    private func initializeSelection() {
        // When not in search mode and no selection exists, select the first item if available
        if selectedFilterItem == nil {
            if !libraryManager.globalSearchText.isEmpty {
                // In search mode, we can still use the "All" item
                let allItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: libraryManager.searchResults.count)
                selectedFilterItem = allItem
            } else if !filteredItems.isEmpty {
                // Not in search mode, select the first available item
                selectedFilterItem = filteredItems.first
            }
        } else if let current = selectedFilterItem, !current.isAllItem,
                  let matching = filteredItems.first(where: { $0.name == current.name && $0.albumId == current.albumId }) {
            // Re-anchor to the current filteredItems instance so selection IDs align after the
            // sidebar was destroyed and recreated (e.g., after switching tabs).
            selectedFilterItem = matching
        }

        // Always sync the sidebar selection with the filter selection
        if let filterItem = selectedFilterItem {
            if filterItem.isAllItem {
                selectedSidebarItem = LibrarySidebarItem(allItemFor: selectedFilterType, count: libraryManager.searchResults.count)
            } else {
                selectedSidebarItem = LibrarySidebarItem(filterItem: filterItem)
            }
        }
    }

    private func handleItemSelection(_ item: LibrarySidebarItem) {
        if selectedSidebarItem?.id == item.id &&
           selectedFilterItem?.name == item.filterName {
            return
        }

        // Update the selected sidebar item
        selectedSidebarItem = item

        if item.filterName.isEmpty {
            // "All" item selected - use appropriate track count based on search state
            let totalCount = libraryManager.searchResults.count
            selectedFilterItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: totalCount)
        } else {
            // Regular filter item - calculate actual count based on current search
            let tracksToFilter = libraryManager.searchResults
            let matchingTracks = tracksToFilter.filter { track in
                selectedFilterType.trackMatches(track, filterValue: item.filterName)
            }

            selectedFilterItem = LibraryFilterItem(
                name: item.filterName,
                count: matchingTracks.count,
                filterType: selectedFilterType
            )
        }
    }

    private func handleFilterTypeChange(_ newType: LibraryFilterType) {
        // Update filtered items first to get the available items
        updateFilteredItems()

        // Reset selection when filter type changes
        if !libraryManager.globalSearchText.isEmpty {
            // In search mode, select "All"
            let totalCount = libraryManager.searchResults.count
            let allItem = LibraryFilterItem.allItem(for: newType, totalCount: totalCount)
            selectedFilterItem = allItem
            selectedSidebarItem = LibrarySidebarItem(allItemFor: newType, count: totalCount)
        } else if !filteredItems.isEmpty {
            // Not in search mode, select the first available item
            selectedFilterItem = filteredItems.first
            if let filterItem = selectedFilterItem {
                selectedSidebarItem = LibrarySidebarItem(filterItem: filterItem)
            }
        } else {
            // No items available
            selectedFilterItem = nil
            selectedSidebarItem = nil
        }

        searchText = ""
    }

    private func updateFilteredItems() {
        // Get items based on whether we're in search mode or not
        var items: [LibraryFilterItem]

        if !libraryManager.globalSearchText.isEmpty {
            items = selectedFilterType.getFilterItems(from: libraryManager.searchResults)
        } else {
            items = libraryManager.getLibraryFilterItems(for: selectedFilterType)
        }

        // Apply local sidebar search filter if present
        if !searchText.isEmpty {
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            items = items.filter { item in
                item.name.localizedCaseInsensitiveContains(trimmedSearch)
            }
        }

        // Apply custom sorting
        filteredItems = sortItemsWithUnknownLast(items)
    }

    // MARK: - Custom Sorting

    private func sortItemsWithUnknownLast(_ items: [LibraryFilterItem]) -> [LibraryFilterItem] {
        if let cache = sortCache,
           cache.sortAscending == sortAscending,
           cache.filterType == selectedFilterType,
           cache.input == items {
            return cache.output
        }

        var unknownItems: [LibraryFilterItem] = []
        var regularItems: [LibraryFilterItem] = []

        for item in items {
            if isUnknownItem(item) {
                unknownItems.append(item)
            } else {
                regularItems.append(item)
            }
        }

        // Sort regular items based on sortAscending state
        regularItems.sort { item1, item2 in
            let comparison = item1.name.localizedCaseInsensitiveCompare(item2.name)
            return sortAscending ?
                comparison == .orderedAscending :
                comparison == .orderedDescending
        }

        let result = regularItems + unknownItems
        sortCache = SortCache(
            input: items,
            sortAscending: sortAscending,
            filterType: selectedFilterType,
            output: result
        )
        return result
    }

    private func isUnknownItem(_ item: LibraryFilterItem) -> Bool {
        item.name == selectedFilterType.unknownPlaceholder
    }

    private func createContextMenuItems(for item: LibrarySidebarItem) -> [ContextMenuItem] {
        // Don't show context menu for "All" items
        guard !item.filterName.isEmpty else { return [] }
        return libraryManager.contextMenuItems(filterType: item.filterType, filterValue: item.filterName, albumId: item.albumId)
    }
}

// MARK: - Native Library Browser Row

/// One row in the Library browser column (Artists, Albums, Genres…), matching
/// Apple Music's circular artist avatars and square album thumbnails.
private struct LibraryBrowserRow: View {
    let item: LibrarySidebarItem

    @EnvironmentObject private var libraryManager: LibraryManager
    @State private var thumbnail: PlatformImage?

    @MainActor private static let cache = NSCache<NSString, PlatformImage>()

    private var isArtistRow: Bool {
        !item.filterName.isEmpty && (item.filterType == .artists || item.filterType == .albumArtists)
    }

    private var isAlbumRow: Bool {
        !item.filterName.isEmpty && item.filterType == .albums
    }

    private var cacheKey: NSString? {
        if isArtistRow { return "lib-artist-\(item.filterName)" as NSString }
        if isAlbumRow { return "lib-album-\(item.albumId.map(String.init) ?? item.filterName)" as NSString }
        return nil
    }

    var body: some View {
        HStack(spacing: 10) {
            leadingArtwork
            Text(item.filterType.localizedDisplay(item.title))
                .font(.system(size: 13))
                .italic(item.title == item.filterType.unknownPlaceholder)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .task(id: item.id) {
            guard let cacheKey else { return }
            if let cached = Self.cache.object(forKey: cacheKey) {
                thumbnail = cached
                return
            }
            let database = libraryManager.databaseManager
            let name = item.filterName
            let albumId = item.albumId
            let isArtist = isArtistRow
            let data = await Task.detached(priority: .utility) {
                if isArtist { return database.getArtistArtworkThumbnail(name: name) }
                guard let albumId else { return nil }
                return database.getAlbumArtworkThumbnail(albumId: albumId)
            }.value
            guard !Task.isCancelled, let data, let image = PlatformImage(data: data) else { return }
            Self.cache.setObject(image, forKey: cacheKey)
            thumbnail = image
        }
    }

    @ViewBuilder private var leadingArtwork: some View {
        if isArtistRow {
            Group {
                if let thumbnail {
                    Image(platformImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.2)
                        Image(systemName: "music.microphone")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 28, height: 28)
            .clipShape(Circle())
        } else if isAlbumRow {
            Group {
                if let thumbnail {
                    Image(platformImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.2)
                        Image(systemName: Icons.opticalDiscFill)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else if let icon = item.icon {
            Image(systemName: icon)
                .font(.system(size: 14))
                .frame(width: 20, height: 20)
        }
    }
}

#Preview {
    @Previewable @State var selectedFilterType: LibraryFilterType = .artists
    @Previewable @State var selectedFilterItem: LibraryFilterItem?
    @Previewable @State var pendingSelection: LibraryFilterRequest?
    @Previewable @State var filteredItems: [LibraryFilterItem] = []
    @Previewable @State var selectedSidebarItem: LibrarySidebarItem?

    LibrarySidebarView(
        selectedFilterType: $selectedFilterType,
        selectedFilterItem: $selectedFilterItem,
        pendingSelection: $pendingSelection,
        filteredItems: $filteredItems,
        selectedSidebarItem: $selectedSidebarItem
    )
    .environmentObject(LibraryManager())
    .frame(width: 250, height: 500)
}
