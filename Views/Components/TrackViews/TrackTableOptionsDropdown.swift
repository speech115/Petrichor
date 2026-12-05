import SwiftUI

// MARK: - Sort Field Enum (ci-exp: замер времени CI)
//
// The base `TrackSortField` declaration lives in `Models/Enums/TrackSortField.swift`
// (shared with iOS via `PlaylistSortManager`). Everything below is the
// `KeyPathComparator<Track>` / `Table`-sort machinery, which reaches into
// macOS-only `sortable*` properties on `Track` declared in `TrackTableView.swift` —
// it stays here, next to the dropdown view that is its only real user.

extension TrackSortField {
    var displayName: String {
        switch self {
        case .trackNumber:    return String(localized: "Track number (#)")
        case .discNumber:     return String(localized: "Disc number")
        case .favorite:       return String(localized: "Favorite")
        case .title:          return String(localized: "Title")
        case .artist:         return String(localized: "Artist")
        case .album:          return String(localized: "Album")
        case .genre:          return String(localized: "Genre")
        case .year:           return String(localized: "Year")
        case .composer:       return String(localized: "Composer")
        case .filename:       return String(localized: "Filename")
        case .duration:       return String(localized: "Duration")
        case .dateAdded:      return String(localized: "Date added")
        case .dateFavorited:  return String(localized: "Date favorited")
        case .playCount:      return String(localized: "Play count")
        case .lastPlayedDate: return String(localized: "Last played")
        case .custom:         return String(localized: "Custom")
        }
    }

    func getComparator(ascending: Bool) -> KeyPathComparator<Track> {
        let sortComparators: [TrackSortField: KeyPathComparator<Track>] = [
            .trackNumber: KeyPathComparator(\Track.sortableTrackNumber, order: ascending ? .forward : .reverse),
            .discNumber: KeyPathComparator(\Track.sortableDiscNumber, order: ascending ? .forward : .reverse),
            .favorite: KeyPathComparator(\Track.sortableIsFavorite, order: ascending ? .forward : .reverse),
            .title: KeyPathComparator(\Track.title, order: ascending ? .forward : .reverse),
            .artist: KeyPathComparator(\Track.artist, order: ascending ? .forward : .reverse),
            .album: KeyPathComparator(\Track.album, order: ascending ? .forward : .reverse),
            .genre: KeyPathComparator(\Track.genre, order: ascending ? .forward : .reverse),
            .year: KeyPathComparator(\Track.year, order: ascending ? .forward : .reverse),
            .composer: KeyPathComparator(\Track.composer, order: ascending ? .forward : .reverse),
            .filename: KeyPathComparator(\Track.filename, order: ascending ? .forward : .reverse),
            .duration: KeyPathComparator(\Track.duration, order: ascending ? .forward : .reverse),
            .dateAdded: KeyPathComparator(\Track.dateAdded, order: ascending ? .forward : .reverse),
            .dateFavorited: KeyPathComparator(\Track.sortableDateFavorited, order: ascending ? .forward : .reverse),
            .playCount: KeyPathComparator(\Track.playCount, order: ascending ? .forward : .reverse),
            .lastPlayedDate: KeyPathComparator(\Track.sortableLastPlayedDate, order: ascending ? .forward : .reverse),
            .custom: KeyPathComparator(\Track.sortableDateAdded, order: .forward)
        ]

        return sortComparators[self] ?? KeyPathComparator(\Track.title, order: ascending ? .forward : .reverse)
    }

    /// User-selectable sort fields. Hidden smart-playlist sort keys like play count and
    /// last played remain supported internally, but are omitted because the table has no
    /// matching visible columns for them.
    static var sortFields: [TrackSortField] {
        [
            .trackNumber, .discNumber, .favorite, .title, .artist, .album, .genre,
            .year, .composer, .filename, .duration, .dateAdded, .dateFavorited
        ]
    }

    // MARK: - Comparator Parsing

    /// Sort field for each key path a track comparator is built on. Reading
    /// the key path directly replaced `String(describing:)` on the
    /// comparator, which cost ~1 ms a call and ran several times per redraw.
    private static let fieldByKeyPath: [PartialKeyPath<Track>: TrackSortField] = [
        \Track.sortableTrackNumber: .trackNumber,
        \Track.sortableDiscNumber: .discNumber,
        \Track.sortableIsFavorite: .favorite,
        \Track.sortableDateAdded: .dateAdded,
        \Track.dateAdded: .dateAdded,
        \Track.sortableDateFavorited: .dateFavorited,
        \Track.sortableLastPlayedDate: .lastPlayedDate,
        \Track.playCount: .playCount,
        \Track.title: .title,
        \Track.artist: .artist,
        \Track.album: .album,
        \Track.genre: .genre,
        \Track.year: .year,
        \Track.composer: .composer,
        \Track.filename: .filename,
        \Track.duration: .duration
    ]

    /// Detect the sort field from a KeyPathComparator array.
    static func detect(from sortOrder: [KeyPathComparator<Track>]) -> TrackSortField {
        guard let firstSort = sortOrder.first else { return .title }
        return fieldByKeyPath[firstSort.keyPath] ?? .title
    }

    /// Detect whether the sort order is ascending from a KeyPathComparator array.
    static func isAscending(from sortOrder: [KeyPathComparator<Track>]) -> Bool {
        (sortOrder.first?.order ?? .forward) == .forward
    }

    /// The UserDefaults storage key (matches rawValue).
    var storageKey: String { rawValue }

    /// Look up a sort field from its storage key.
    static func from(storageKey: String) -> TrackSortField? {
        TrackSortField(rawValue: storageKey)
    }
}

// MARK: - TrackTableOptionsDropdown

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

            Divider()

            Section("Sort order") {
                Toggle("Ascending", isOn: Binding(
                    get: { isAscending },
                    set: { _ in setSortAscending(true) }
                ))

                Toggle("Descending", isOn: Binding(
                    get: { !isAscending },
                    set: { _ in setSortAscending(false) }
                ))
            }
            .disabled(!canChangeSortOrder)

            Divider()

            Section("Row size") {
                ForEach([TableRowSize.expanded, TableRowSize.compact], id: \.self) { size in
                    Toggle(size.displayName, isOn: Binding(
                        get: { tableRowSize == size },
                        set: { _ in setRowSize(size) }
                    ))
                }
            }
        } label: {
            label()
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
