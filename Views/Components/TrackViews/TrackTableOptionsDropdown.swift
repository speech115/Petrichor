import SwiftUI

struct TrackTableOptionsDropdown: View {
    @Binding var sortOrder: [KeyPathComparator<Track>]
    @Binding var tableRowSize: TableRowSize
    private let playlistID: UUID?
    private let showCustomSort: Bool
    /// In the window toolbar the system draws the button: no hover pad of our own.
    private let isToolbarItem: Bool
    @State private var isCustomSort = false

    init(
        sortOrder: Binding<[KeyPathComparator<Track>]>,
        tableRowSize: Binding<TableRowSize>,
        playlistID: UUID? = nil,
        showCustomSort: Bool = false,
        isToolbarItem: Bool = false
    ) {
        self._sortOrder = sortOrder
        self._tableRowSize = tableRowSize
        self.playlistID = playlistID
        self.showCustomSort = showCustomSort
        self.isToolbarItem = isToolbarItem
    }

    private var currentSortField: TrackSortField {
        if isCustomSort {
            return .custom
        }
        return TrackSortField.detect(from: sortOrder)
    }

    private var isAscending: Bool {
        TrackSortField.isAscending(from: sortOrder)
    }

    private var canChangeSortOrder: Bool {
        !isCustomSort && TrackSortField.sortFields.contains(currentSortField)
    }

    var body: some View {
        Group {
            if isToolbarItem {
                optionsMenu {
                    Label("Sort and display options", systemImage: "line.3.horizontal.decrease")
                        .fontWeight(.medium)
                }
                .menuIndicator(.hidden)
            } else {
                optionsMenu {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 14)
                .hoverEffect(activeBackgroundColor: Color(platformColor: .windowBackgroundColor))
            }
        }
        .help("Sort and display options")
        .onAppear {
            syncCustomSortState()
        }
        .onChange(of: sortOrder) {
            // When parent updates sortOrder (e.g. playlist switch), re-sync custom state
            syncCustomSortState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .trackTableSortChanged)) { notification in
            if notification.userInfo?["fromTable"] as? Bool == true,
               let newSortOrder = notification.userInfo?["sortOrder"] as? [KeyPathComparator<Track>] {
                sortOrder = newSortOrder
                // Table column header click overrides custom sort
                if isCustomSort {
                    isCustomSort = false
                }
            }
            if let customSort = notification.userInfo?["isCustomSort"] as? Bool {
                isCustomSort = customSort
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .trackTableRowSizeChanged)) { notification in
            if notification.userInfo?["fromTable"] as? Bool == true,
               let newRowSize = notification.userInfo?["rowSize"] as? TableRowSize {
                tableRowSize = newRowSize
            }
        }
    }

    private func optionsMenu<MenuLabel: View>(@ViewBuilder label: () -> MenuLabel) -> some View {
        Menu {
            sortBySection
            Divider()
            sortOrderSection
                .disabled(!canChangeSortOrder)
            Divider()
            rowSizeSection
        } label: {
            label()
        }
    }

    @ViewBuilder private var sortBySection: some View {
        Section("Sort by") {
            ForEach(TrackSortField.sortFields, id: \.self) { field in
                Toggle(field.displayName, isOn: Binding(
                    get: { currentSortField == field },
                    set: { _ in setSortField(field) }
                ))
            }
            if showCustomSort {
                Divider()
                Toggle(TrackSortField.custom.displayName, isOn: Binding(
                    get: { isCustomSort },
                    set: { _ in setSortField(.custom) }
                ))
            }
        }
    }

    @ViewBuilder private var sortOrderSection: some View {
        Section("Sort order") {
            Toggle("Ascending", isOn: Binding(get: { isAscending }, set: { _ in setSortAscending(true) }))
            Toggle("Descending", isOn: Binding(get: { !isAscending }, set: { _ in setSortAscending(false) }))
        }
    }

    @ViewBuilder private var rowSizeSection: some View {
        Section("Row size") {
            ForEach([TableRowSize.expanded, TableRowSize.compact], id: \.self) { size in
                Toggle(size.displayName, isOn: Binding(
                    get: { tableRowSize == size },
                    set: { _ in setRowSize(size) }
                ))
            }
        }
    }

    // MARK: - Helper Methods

    private func syncCustomSortState() {
        if let playlistID = playlistID {
            isCustomSort = PlaylistSortManager.shared.getSortField(for: playlistID) == .custom
        } else {
            isCustomSort = false
        }
    }

    private func setSortField(_ field: TrackSortField) {
        let isCustom = field == .custom
        isCustomSort = isCustom

        if let playlistID = playlistID {
            PlaylistSortManager.shared.setSortField(field, for: playlistID)
        }

        let newComparator = field.getComparator(ascending: isAscending)
        let userDefaultsKey = playlistID != nil ? "playlistTableSortOrder" : "trackTableSortOrder"

        NotificationCenter.default.post(
            name: .trackTableSortChanged,
            object: nil,
            userInfo: [
                "sortOrder": [newComparator],
                "userDefaultsKey": userDefaultsKey,
                "isCustomSort": isCustom
            ]
        )
    }

    private func setSortAscending(_ ascending: Bool) {
        let newComparator = currentSortField.getComparator(ascending: ascending)

        let userDefaultsKey = playlistID != nil ? "playlistTableSortOrder" : "trackTableSortOrder"

        if let playlistID = playlistID {
            PlaylistSortManager.shared.setSortAscending(ascending, for: playlistID)
        }

        NotificationCenter.default.post(
            name: .trackTableSortChanged,
            object: nil,
            userInfo: [
                "sortOrder": [newComparator],
                "userDefaultsKey": userDefaultsKey,
                "isCustomSort": false
            ]
        )
    }

    private func setRowSize(_ size: TableRowSize) {
        UserDefaults.standard.set(size.rawValue, forKey: "trackTableRowSize")

        NotificationCenter.default.post(
            name: .trackTableRowSizeChanged,
            object: nil,
            userInfo: ["rowSize": size]
        )
    }
}
