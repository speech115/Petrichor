import Foundation

/// What the main window's center shows; the sidebar rows and search pick it.
enum Sections: String, CaseIterable, Identifiable {
    case home
    case discover
    case library
    case playlists
    /// The Search page with its own field, the sidebar's first row.
    case search

    var id: String { rawValue }

    var label: String {
        switch self {
        case .home: return String(localized: "Home")
        case .discover: return String(localized: "Discover")
        case .library: return String(localized: "Library")
        case .playlists: return String(localized: "Playlists")
        case .search: return String(localized: "Search")
        }
    }

    var icon: String {
        switch self {
        // The Music app's Home glyph on macOS.
        case .home: return "house"
        case .discover: return Icons.sparkles
        case .library: return Icons.customMusicNoteRectangleStack
        case .playlists: return Icons.musicNoteList
        case .search: return Icons.magnifyingGlass
        }
    }
}
