import SwiftUI

/// Which columns a track table opens with.
enum TrackTableLayout {
    /// The library columns the user customizes once for every table.
    case standard
    /// An album page, as on the iPhone: track number, title, artist and
    /// duration, without artwork or column headers.
    case album
}

extension TrackTableView {
    func handleSortOrderChange(oldValue: [KeyPathComparator<Track>], newValue: [KeyPathComparator<Track>]) {
        guard oldValue != newValue else { return }
        if isCustomSort { isCustomSort = false }

        if let playlistID {
            PlaylistSortManager.shared.setSortField(TrackSortField.detect(from: newValue), for: playlistID)
            PlaylistSortManager.shared.setSortAscending(TrackSortField.isAscending(from: newValue), for: playlistID)
        }

        performBackgroundSort(with: newValue)
        saveSortOrderToUserDefaults(newValue, key: "trackTableSortOrder")

        NotificationCenter.default.post(
            name: .trackTableSortChanged,
            object: nil,
            userInfo: ["sortOrder": newValue, "fromTable": true]
        )
    }

    func handleTracksChange(_ newTracks: [Track]) {
        guard !newTracks.isEmpty else { return }
        if let playlistID {
            isCustomSort = PlaylistSortManager.shared.getSortField(for: playlistID) == .custom
        }

        if isCustomSort {
            sortGeneration &+= 1
            sortedTracks = newTracks
        } else {
            performBackgroundSort(with: sortOrder)
        }

        trackFavorites = Dictionary(
            uniqueKeysWithValues: newTracks.compactMap { track in
                track.trackId.map { ($0, track.isFavorite) }
            }
        )
        favoritesRevision &+= 1
    }

    /// Sorts off the main thread: comparing titles of a few thousand tracks
    /// takes ~50 ms. Every write to `sortedTracks` bumps `sortGeneration`, so a
    /// slower, older sort never replaces a newer list.
    func performBackgroundSort(with newSortOrder: [KeyPathComparator<Track>]) {
        sortGeneration &+= 1
        if isCustomSort {
            sortedTracks = tracks
            return
        }

        let generation = sortGeneration
        let initialTracks = tracks

        Task.detached(priority: .userInitiated) {
            let sorted = initialTracks.sorted(using: newSortOrder)
            await MainActor.run {
                guard generation == self.sortGeneration else { return }
                self.sortedTracks = sorted
            }
        }
    }

    func saveSortOrderToUserDefaults(
        _ sortOrder: [KeyPathComparator<Track>],
        key: String = "trackTableSortOrder"
    ) {
        let field = TrackSortField.detect(from: sortOrder)
        let ascending = TrackSortField.isAscending(from: sortOrder)
        let storage: [String: AnyHashable] = ["key": field.storageKey, "ascending": ascending]
        UserDefaults.standard.set(storage, forKey: key)
    }

    func handlePlayEntityNotification(_ notification: Notification) {
        guard !sortedTracks.isEmpty,
              let notificationEntityId = notification.userInfo?["entityId"] as? String,
              entityID?.uuidString == notificationEntityId else { return }

        let shuffle = notification.userInfo?["shuffle"] as? Bool ?? false
        playlistManager.isShuffleEnabled = shuffle

        var tracksForPlayback = sortedTracks
        if shuffle { tracksForPlayback.shuffle() }

        if let firstTrack = tracksForPlayback.first {
            playlistManager.playTrack(firstTrack, fromTracks: tracksForPlayback)
            playlistManager.currentQueueSource = .library
        }
    }

    func handlePlayPlaylistNotification(_ notification: Notification) {
        guard let notificationPlaylistID = notification.userInfo?["playlistID"] as? UUID,
              notificationPlaylistID == playlistID,
              !sortedTracks.isEmpty,
              let playlist = playlistManager.playlists.first(where: { $0.id == playlistID }) else { return }

        let shuffle = notification.userInfo?["shuffle"] as? Bool ?? false
        playlistManager.isShuffleEnabled = shuffle

        var tracksForPlayback = sortedTracks
        if shuffle { tracksForPlayback.shuffle() }

        if let firstTrack = tracksForPlayback.first {
            playlistManager.playTrack(firstTrack, fromTracks: tracksForPlayback)
            playlistManager.currentPlaylist = playlist
            playlistManager.queueSourceName = playlist.name
            playlistManager.currentQueueSource = .playlist
        }
    }

    func handleSortChangedNotification(_ notification: Notification) {
        if let customSort = notification.userInfo?["isCustomSort"] as? Bool {
            isCustomSort = customSort
            if customSort {
                sortGeneration &+= 1
                sortedTracks = tracks
                return
            }
        }

        if let newSortOrder = notification.userInfo?["sortOrder"] as? [KeyPathComparator<Track>] {
            sortOrder = newSortOrder
            let userDefaultsKey = notification.userInfo?["userDefaultsKey"] as? String ?? "trackTableSortOrder"
            saveSortOrderToUserDefaults(newSortOrder, key: userDefaultsKey)
        }
    }

    func handleRowSizeChangedNotification(_ notification: Notification) {
        if let newRowSize = notification.userInfo?["rowSize"] as? TableRowSize {
            tableRowSize = newRowSize
        }
    }

    func handleTrackFavoriteStatusChanged(_ notification: Notification) {
        guard let updatedTrack = notification.userInfo?["track"] as? Track,
              let trackId = updatedTrack.trackId else { return }

        trackFavorites[trackId] = updatedTrack.isFavorite
        favoritesRevision &+= 1
        guard let index = sortedTracks.firstIndex(where: { $0.trackId == trackId }) else { return }

        let sortField = TrackSortField.detect(from: sortOrder)
        let needsResort = sortField == .favorite || sortField == .dateFavorited

        if needsResort {
            var updatedTracks = sortedTracks
            updatedTracks[index].isFavorite = updatedTrack.isFavorite
            updatedTracks[index].dateFavorited = updatedTrack.dateFavorited
            sortGeneration &+= 1
            sortedTracks = updatedTracks.sorted(using: sortOrder)
        } else {
            sortedTracks[index].isFavorite = updatedTrack.isFavorite
            sortedTracks[index].dateFavorited = updatedTrack.dateFavorited
        }
    }
}

// MARK: - Track Extension for Sorting

extension Track {
    var sortableTrackNumber: Int { trackNumber ?? Int.max }
    var sortableDiscNumber: Int { discNumber ?? Int.max }
    var sortableDateAdded: Date { dateAdded ?? Date.distantPast }
    var sortableDateFavorited: Date { dateFavorited ?? Date.distantPast }
    var sortableIsFavorite: Int { isFavorite ? 0 : 1 }
}

// MARK: - Sort Field Comparator Mapping

extension TrackSortField {
    var displayName: String {
        switch self {
        case .trackNumber: return String(localized: "Track number (#)")
        case .discNumber: return String(localized: "Disc number")
        case .favorite: return String(localized: "Favorite")
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .genre: return String(localized: "Genre")
        case .year: return String(localized: "Year")
        case .composer: return String(localized: "Composer")
        case .filename: return String(localized: "Filename")
        case .duration: return String(localized: "Duration")
        case .dateAdded: return String(localized: "Date added")
        case .dateFavorited: return String(localized: "Date favorited")
        case .playCount: return String(localized: "Play count")
        case .lastPlayedDate: return String(localized: "Last played")
        case .custom: return String(localized: "Custom")
        }
    }

    func getComparator(ascending: Bool) -> KeyPathComparator<Track> {
        let order: SortOrder = ascending ? .forward : .reverse
        let sortComparators: [TrackSortField: KeyPathComparator<Track>] = [
            .trackNumber: KeyPathComparator(\Track.sortableTrackNumber, order: order),
            .discNumber: KeyPathComparator(\Track.sortableDiscNumber, order: order),
            .favorite: KeyPathComparator(\Track.sortableIsFavorite, order: order),
            .title: KeyPathComparator(\Track.title, order: order),
            .artist: KeyPathComparator(\Track.artist, order: order),
            .album: KeyPathComparator(\Track.album, order: order),
            .genre: KeyPathComparator(\Track.genre, order: order),
            .year: KeyPathComparator(\Track.year, order: order),
            .composer: KeyPathComparator(\Track.composer, order: order),
            .filename: KeyPathComparator(\Track.filename, order: order),
            .duration: KeyPathComparator(\Track.duration, order: order),
            .dateAdded: KeyPathComparator(\Track.dateAdded, order: order),
            .dateFavorited: KeyPathComparator(\Track.sortableDateFavorited, order: order),
            .playCount: KeyPathComparator(\Track.playCount, order: order),
            .lastPlayedDate: KeyPathComparator(\Track.sortableLastPlayedDate, order: order),
            .custom: KeyPathComparator(\Track.sortableDateAdded, order: .forward)
        ]
        return sortComparators[self] ?? KeyPathComparator(\Track.title, order: order)
    }

    static var sortFields: [TrackSortField] {
        [
            .trackNumber, .discNumber, .favorite, .title, .artist, .album, .genre,
            .year, .composer, .filename, .duration, .dateAdded, .dateFavorited
        ]
    }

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

    static func detect(from sortOrder: [KeyPathComparator<Track>]) -> TrackSortField {
        guard let firstSort = sortOrder.first else { return .title }
        return fieldByKeyPath[firstSort.keyPath] ?? .title
    }

    static func isAscending(from sortOrder: [KeyPathComparator<Track>]) -> Bool {
        (sortOrder.first?.order ?? .forward) == .forward
    }

    var storageKey: String { rawValue }

    static func from(storageKey: String) -> TrackSortField? {
        TrackSortField(rawValue: storageKey)
    }
}
