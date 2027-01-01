import SwiftUI

struct LibrarySidebarView: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @Binding var selectedFilterType: LibraryFilterType
    @Binding var selectedFilterItem: LibraryFilterItem?
    @Binding var pendingSelection: LibraryFilterRequest?
    @Binding var filteredItems: [LibraryFilterItem]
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
        itemsList
            .onAppear {
                updateFilteredItems()
                // Once the items are available.
                DispatchQueue.main.async { initializeSelection() }
            }
            .onChange(of: selectedFilterType) {
                updateFilteredItems()
                selectedFilterItem = defaultSelection
                searchText = ""
            }
            .onChange(of: searchText) { updateFilteredItems() }
            .onChange(of: sortAscending) { updateFilteredItems() }
            .onChange(of: libraryManager.libraryRevision) { updateFilteredItems() }
            .onChange(of: libraryManager.searchResults) { updateFilteredItems() }
            .onChange(of: libraryManager.globalSearchText) { oldValue, newValue in
                handleGlobalSearchChange(from: oldValue, to: newValue)
            }
            .onChange(of: pendingSelection) { _, request in handlePendingSelection(request) }
            .onReceive(NotificationCenter.default.publisher(for: .libraryDataDidChange)) { _ in
                updateFilteredItems()
            }
    }

    @ViewBuilder private var itemsList: some View {
        let items = (isSearchingLibrary ? [allItem] : []) + filteredItems
        if items.isEmpty {
            ContentUnavailableView(String(localized: "No Items"), systemImage: "tray")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: selection) {
                ForEach(items) { item in
                    LibraryBrowserRow(item: item)
                        .tag(item)
                        .listRowSeparator(.visible)
                        .contextMenu {
                            ForEach(contextMenuItems(for: item), id: \.id) { ContextMenuItemView(item: $0) }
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

    /// A click on empty space clears the list's selection; the page keeps its item.
    private var selection: Binding<LibraryFilterItem?> {
        Binding { selectedFilterItem } set: { if let item = $0 { selectedFilterItem = item } }
    }
}

#Preview {
    @Previewable @State var selectedFilterType: LibraryFilterType = .artists
    @Previewable @State var selectedFilterItem: LibraryFilterItem?
    @Previewable @State var pendingSelection: LibraryFilterRequest?
    @Previewable @State var filteredItems: [LibraryFilterItem] = []
    @Previewable @State var searchText = ""
    @Previewable @State var sortAscending = true

    LibrarySidebarView(
        selectedFilterType: $selectedFilterType,
        selectedFilterItem: $selectedFilterItem,
        pendingSelection: $pendingSelection,
        filteredItems: $filteredItems,
        searchText: $searchText,
        sortAscending: $sortAscending
    )
    .environmentObject(LibraryManager())
    .frame(width: 250, height: 500)
}
