import SwiftUI

struct LibrarySidebarView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var selectedFilterType: LibraryFilterType
    @Binding var selectedFilterItem: LibraryFilterItem?
    @Binding var pendingSelection: LibraryFilterRequest?
    @Binding var filteredItems: [LibraryFilterItem]
    @Binding var selectedSidebarItem: LibrarySidebarItem?
    /// The toolbar's "Find in Artists" field and sort order, owned by the page.
    @Binding var searchText: String
    @Binding var sortAscending: Bool
    @State var sortCache: SortCache?

    struct SortCache {
        let input: [LibraryFilterItem]
        let sortAscending: Bool
        let filterType: LibraryFilterType
        let output: [LibraryFilterItem]
    }

    var body: some View {
        nativeItemsList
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
            handleGlobalSearchChange(from: oldValue, to: newValue)
        }
        .onChange(of: pendingSelection) { _, request in
            handlePendingSelection(request)
        }
        .onChange(of: libraryManager.searchResults) {
            updateFilteredItems()
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
            updateFilteredItems()
        }
    }

    private func handleGlobalSearchChange(from oldValue: String, to newValue: String) {
        Task {
            try? await Task.sleep(nanoseconds: TimeConstants.searchDebounceDuration)
            await MainActor.run {
                updateFilteredItems()

                if oldValue.isEmpty && !newValue.isEmpty {
                    let totalCount = libraryManager.searchResults.count
                    let allItem = LibraryFilterItem.allItem(for: selectedFilterType, totalCount: totalCount)
                    selectedFilterItem = allItem
                    selectedSidebarItem = LibrarySidebarItem(allItemFor: selectedFilterType, count: totalCount)
                } else if !oldValue.isEmpty && newValue.isEmpty {
                    if let currentSelection = selectedFilterItem, currentSelection.isAllItem {
                        if autoSelectsFirstItem, !filteredItems.isEmpty {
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

    private func handlePendingSelection(_ request: LibraryFilterRequest?) {
        guard let request else { return }
        pendingSelection = nil

        let allItems = libraryManager.getLibraryFilterItems(for: selectedFilterType)
        let matchingItem = allItems.first { item in
            if selectedFilterType == .albums, let albumId = request.albumId {
                return item.albumId == albumId
            }
            if selectedFilterType.usesMultiArtistParsing {
                return ArtistParser.normalizeArtistName(item.name) == ArtistParser.normalizeArtistName(request.value)
            }
            return item.name == request.value
        }

        if let item = matchingItem {
            searchText = item.name
            selectedFilterItem = item
            selectedSidebarItem = LibrarySidebarItem(filterItem: item)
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
                    .listRowSeparator(.visible)
                    .contextMenu {
                        ForEach(createContextMenuItems(for: item), id: \.id) { menuItem in
                            ContextMenuItemView(item: menuItem)
                        }
                    }
            }
            // A plain list with separators, as the Music app's artist column:
            // not a sidebar, which VoiceOver would also announce as one.
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .softTopScrollEdgeEffect()
        }
    }
}

#Preview {
    @Previewable @State var selectedFilterType: LibraryFilterType = .artists
    @Previewable @State var selectedFilterItem: LibraryFilterItem?
    @Previewable @State var pendingSelection: LibraryFilterRequest?
    @Previewable @State var filteredItems: [LibraryFilterItem] = []
    @Previewable @State var selectedSidebarItem: LibrarySidebarItem?
    @Previewable @State var searchText = ""
    @Previewable @State var sortAscending = true

    LibrarySidebarView(
        selectedFilterType: $selectedFilterType,
        selectedFilterItem: $selectedFilterItem,
        pendingSelection: $pendingSelection,
        filteredItems: $filteredItems,
        selectedSidebarItem: $selectedSidebarItem,
        searchText: $searchText,
        sortAscending: $sortAscending
    )
    .environmentObject(LibraryManager())
    .frame(width: 250, height: 500)
}
