import Foundation

/// The smart playlists every library starts with. Raw values are the stored names.
enum BuiltInPlaylist: String, CaseIterable {
    case favorites = "Favorites"
    case mostPlayed = "Top 25 Most Played"
    case recentlyPlayed = "Top 25 Recently Played"

    var displayName: String {
        switch self {
        case .favorites:
            String(localized: "Favorite Songs", comment: "Display name for the built-in Favorites smart playlist, as Music names it.")
        case .mostPlayed: String(localized: "Top 25 Most Played")
        case .recentlyPlayed: String(localized: "Top 25 Recently Played")
        }
    }

    var icon: String {
        switch self {
        case .favorites: Icons.starFill
        case .mostPlayed: Icons.chartUptrendFill
        case .recentlyPlayed: Icons.clockFill
        }
    }

    var emptyTitle: String {
        switch self {
        case .favorites: String(localized: "No Favorite Songs")
        case .mostPlayed: String(localized: "No Frequently Played Songs")
        case .recentlyPlayed: String(localized: "No Recently Played Songs")
        }
    }

    var emptyMessage: String {
        switch self {
        case .favorites: String(localized: "Mark songs as favorites to see them here")
        case .mostPlayed: String(localized: "Songs played 5 or more times will appear here")
        case .recentlyPlayed: String(localized: "Songs played in the last week will appear here")
        }
    }

    private var criteria: SmartPlaylistCriteria {
        switch self {
        case .favorites:
            SmartPlaylistCriteria(
                rules: [.init(field: "isFavorite", condition: .equals, value: "true")],
                sortBy: "dateFavorited",
                sortAscending: false
            )
        case .mostPlayed:
            SmartPlaylistCriteria(
                rules: [.init(field: "playCount", condition: .greaterThanOrEqual, value: "5")],
                limit: 25,
                sortBy: "playCount",
                sortAscending: false
            )
        case .recentlyPlayed:
            SmartPlaylistCriteria(
                rules: [.init(field: "lastPlayedDate", condition: .greaterThan, value: "7days")],
                limit: 25,
                sortBy: "lastPlayedDate",
                sortAscending: false
            )
        }
    }

    func makePlaylist() -> Playlist {
        Playlist(name: rawValue, criteria: criteria, isUserEditable: false)
    }
}

extension Playlist {
    /// Nil for the user's own playlists, whatever their name.
    var builtIn: BuiltInPlaylist? {
        type == .smart && !isUserEditable ? BuiltInPlaylist(rawValue: name) : nil
    }

    var localizedName: String { builtIn?.displayName ?? name }

    var defaultIcon: String {
        builtIn?.icon ?? (type == .smart ? Icons.smartPlaylist : Icons.musicNoteList)
    }
}
