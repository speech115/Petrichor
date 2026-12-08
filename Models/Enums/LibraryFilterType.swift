import Foundation

enum LibraryFilterType: String, CaseIterable, Sendable {
    case artists = "Artists"
    case albums = "Albums"
    case albumArtists = "Album Artists"
    case composers = "Composers"
    case genres = "Genres"
    case decades = "Decades"
    case years = "Years"

    // MARK: - Computed Props

    /// Declaration order. Sidebar item ids are built from it, so new cases go last.
    var stableIndex: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    /// The English "Unknown X" sentinel stored for a missing value.
    var unknownPlaceholder: String {
        "Unknown \(rawValue.dropLast())"
    }

    /// Localized plural label for display (e.g. sidebar section, menu title).
    /// Distinct from `rawValue`, which stays English and is used as a stable
    /// identifier for persistence and queries.
    var pluralDisplayName: String {
        switch self {
        case .artists: return String(localized: "Artists")
        case .albums: return String(localized: "Albums")
        case .albumArtists: return String(localized: "Album Artists")
        case .composers: return String(localized: "Composers")
        case .genres: return String(localized: "Genres")
        case .decades: return String(localized: "Decades")
        case .years: return String(localized: "Years")
        }
    }

    /// Localized label shown in place of the stored English `unknownPlaceholder`
    /// at display sites. The stored value stays English so grouping, queries,
    /// and persistence remain stable.
    var localizedUnknownPlaceholder: String {
        switch self {
        case .artists: return String(localized: "Unknown Artist")
        case .albums: return String(localized: "Unknown Album")
        case .albumArtists: return String(localized: "Unknown Album Artist")
        case .composers: return String(localized: "Unknown Composer")
        case .genres: return String(localized: "Unknown Genre")
        case .decades: return String(localized: "Unknown Decade")
        case .years: return String(localized: "Unknown Year")
        }
    }

    /// Maps a stored value to its display label, translating only the English
    /// "Unknown X" sentinel and leaving real metadata untouched. Use at display
    /// sites only — never for sorting, grouping, querying, or persistence.
    func localizedDisplay(_ value: String) -> String {
        value == unknownPlaceholder ? localizedUnknownPlaceholder : value
    }

    /// Localized title for the "all items" row (full phrase for correct word
    /// order across languages).
    var allItemsTitle: String {
        switch self {
        case .artists: return String(localized: "All Artists")
        case .albums: return String(localized: "All Albums")
        case .albumArtists: return String(localized: "All Album Artists")
        case .composers: return String(localized: "All Composers")
        case .genres: return String(localized: "All Genres")
        case .decades: return String(localized: "All Decades")
        case .years: return String(localized: "All Years")
        }
    }

    var filterPlaceholder: String {
        switch self {
        case .artists: return String(localized: "Filter Artists...")
        case .albums: return String(localized: "Filter Albums...")
        case .albumArtists: return String(localized: "Filter Album Artists...")
        case .composers: return String(localized: "Filter Composers...")
        case .genres: return String(localized: "Filter Genres...")
        case .decades: return String(localized: "Filter Decades...")
        case .years: return String(localized: "Filter Years...")
        }
    }

    var allItemIcon: String {
        self == .artists ? Icons.person2Fill : icon
    }

    var icon: String {
        switch self {
        case .artists: return Icons.personFill
        case .albums: return Icons.opticalDiscFill
        case .albumArtists: return Icons.person2CropSquareStackFill
        case .composers: return Icons.person2Wave2Fill
        case .genres: return Icons.musicPagesFill
        case .decades: return Icons.calendarBadgeClock
        case .years: return Icons.calendarCircleFill
        }
    }

    var emptyStateMessage: String {
        switch self {
        case .artists: return String(localized: "No artists found in your library")
        case .albums: return String(localized: "No albums found in your library")
        case .albumArtists: return String(localized: "No album artists found in your library")
        case .composers: return String(localized: "No composers found in your library")
        case .genres: return String(localized: "No genres found in your library")
        case .decades: return String(localized: "No decades found in your library")
        case .years: return String(localized: "No release years found in your library")
        }
    }

    var usesMultiArtistParsing: Bool {
        artistRole != nil
    }

    /// The `TrackArtist.Role` this category's tracks relate through, for categories whose value is
    /// a multi-artist string. Also selects the name lookup `ArtistParser` parses against.
    var artistRole: String? {
        switch self {
        case .artists: return TrackArtist.Role.artist
        case .albumArtists: return TrackArtist.Role.albumArtist
        case .composers: return TrackArtist.Role.composer
        default: return nil
        }
    }

    // MARK: - Methods

    func getValue(from track: Track) -> String {
        switch self {
        case .artists: return track.artist
        case .albums: return track.album
        case .albumArtists: return track.albumArtist ?? ""
        case .composers: return track.composer
        case .genres: return track.genre
        case .decades, .years: return yearValue(from: track)
        }
    }

    private func yearValue(from track: Track) -> String {
        guard self == .decades else { return track.year }
        guard let yearInt = Int(track.year.prefix(4)) else { return unknownPlaceholder }
        return "\((yearInt / 10) * 10)s"
    }

    func getFilterItems(from tracks: [Track]) -> [LibraryFilterItem] {
        guard usesMultiArtistParsing else {
            var counts: [String: Int] = [:]
            for track in tracks {
                let value = getValue(from: track)
                counts[value.isEmpty ? unknownPlaceholder : value, default: 0] += 1
            }
            return counts.map { LibraryFilterItem(name: $0.key, count: $0.value, filterType: self) }
        }
        // One item per normalized artist: each track counts once, the longest spelling is shown.
        var groups: [String: (name: String, tracks: Set<Track>)] = [:]
        for track in tracks {
            for artist in ArtistParser.parse(getValue(from: track), unknownPlaceholder: unknownPlaceholder, role: artistRole) {
                let key = ArtistParser.normalizeArtistName(artist)
                var group = groups[key] ?? (artist, [])
                if artist.count > group.name.count { group.name = artist }
                group.tracks.insert(track)
                groups[key] = group
            }
        }
        return groups.values.map { LibraryFilterItem(name: $0.name, count: $0.tracks.count, filterType: self) }
    }

    func trackMatches(_ track: Track, filterValue: String) -> Bool {
        let value = getValue(from: track)
        if filterValue == unknownPlaceholder {
            guard self == .decades else { return value.isEmpty || value == unknownPlaceholder }
            // A year outside 1900...2100 is as unknown as no year.
            return Int(track.year.prefix(4)).map { $0 < 1900 || $0 > 2100 } ?? true
        }
        guard usesMultiArtistParsing else { return value == filterValue }
        let normalizedFilter = ArtistParser.normalizeArtistName(filterValue)
        return ArtistParser.parse(value, unknownPlaceholder: unknownPlaceholder, role: artistRole).contains { artist in
            artist == filterValue || ArtistParser.normalizeArtistName(artist) == normalizedFilter
        }
    }
}

struct LibraryFilterRequest: Equatable {
    let filterType: LibraryFilterType
    let value: String
    let albumId: Int64?

    init(filterType: LibraryFilterType, value: String, albumId: Int64? = nil) {
        self.filterType = filterType
        self.value = value
        self.albumId = albumId
    }
}
