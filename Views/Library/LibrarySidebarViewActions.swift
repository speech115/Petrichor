import SwiftUI

extension LibrarySidebarView {
    // MARK: - Selection

    var isSearchingLibrary: Bool { !libraryManager.globalSearchText.isEmpty }

    var allItem: LibraryFilterItem {
        .allItem(for: selectedFilterType, totalCount: libraryManager.searchResults.count)
    }

    /// "All" while searching, otherwise the first item. The Music app opens
    /// Artists on "Select an Artist" rather than on the first artist.
    var defaultSelection: LibraryFilterItem? {
        if isSearchingLibrary { return allItem }
        return selectedFilterType == .artists ? nil : filteredItems.first
    }

    func initializeSelection() {
        guard let current = selectedFilterItem else {
            selectedFilterItem = defaultSelection
            return
        }
        // Re-anchor to the current item, whose count may have changed while
        // another section was open.
        if let matching = filteredItems.first(where: { $0.name == current.name && $0.albumId == current.albumId }) {
            selectedFilterItem = matching
        }
    }

    func handleGlobalSearchChange(from oldValue: String, to newValue: String) {
        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            updateFilteredItems()
            let startedSearching = oldValue.isEmpty && !newValue.isEmpty
            let stoppedSearching = !oldValue.isEmpty && newValue.isEmpty
            if startedSearching || (stoppedSearching && selectedFilterItem?.isAllItem == true) {
                selectedFilterItem = defaultSelection
            }
        }
    }

    func handlePendingSelection(_ request: LibraryFilterRequest?) {
        guard let request else { return }
        pendingSelection = nil

        let match = libraryManager.getLibraryFilterItems(for: selectedFilterType).first { item in
            if selectedFilterType == .albums, let albumId = request.albumId {
                return item.albumId == albumId
            }
            if selectedFilterType.usesMultiArtistParsing {
                return ArtistParser.normalizeArtistName(item.name) == ArtistParser.normalizeArtistName(request.value)
            }
            return item.name == request.value
        }
        guard let match else { return }
        searchText = match.name
        selectedFilterItem = match
        updateFilteredItems()
    }

    // MARK: - Items

    func updateFilteredItems() {
        let items = isSearchingLibrary
            ? selectedFilterType.getFilterItems(from: libraryManager.searchResults)
            : libraryManager.getLibraryFilterItems(for: selectedFilterType)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredItems = sortedWithUnknownLast(
            query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
        )
    }

    private func sortedWithUnknownLast(_ items: [LibraryFilterItem]) -> [LibraryFilterItem] {
        if let cache = sortCache,
           cache.sortAscending == sortAscending,
           cache.filterType == selectedFilterType,
           cache.input == items {
            return cache.output
        }

        let unknownName = selectedFilterType.unknownPlaceholder
        let order: ComparisonResult = sortAscending ? .orderedAscending : .orderedDescending
        let result = items
            .filter { $0.name != unknownName }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == order }
            + items.filter { $0.name == unknownName }
        sortCache = SortCache(
            input: items,
            sortAscending: sortAscending,
            filterType: selectedFilterType,
            output: result
        )
        return result
    }

    func contextMenuItems(for item: LibraryFilterItem) -> [ContextMenuItem] {
        guard !item.isAllItem else { return [] }
        return libraryManager.contextMenuItems(filterType: item.filterType, filterValue: item.name, albumId: item.albumId)
    }
}
