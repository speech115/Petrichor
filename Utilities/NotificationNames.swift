//
//  NotificationNames.swift
//  Petrichor
//
//  Global notification identifiers and icon selection helpers.
//

import Foundation

// MARK: - Global Event Notifications

extension Notification.Name {
    static let initialScanStarted = Notification.Name("initialScanStarted")
    static let checkInitialScanThreshold = Notification.Name("checkInitialScanThreshold")
    static let initialScanCompleted = Notification.Name("initialScanCompleted")
    static let foldersAddedToDatabase = Notification.Name("foldersAddedToDatabase")

    static let libraryDataDidChange = Notification.Name("LibraryDataDidChange")
    /// An artist's photo was written or removed; posted off the main thread.
    static let artistArtworkDidChange = Notification.Name("ArtistArtworkDidChange")
    /// The database was wiped and re-migrated (`DatabaseManager.resetDatabase()`
    /// via `LibraryManager.resetAllData()`): row ids restart from 1, so a
    /// listener that tracks state keyed by id (`iOS/SpotlightIndexer.swift`)
    /// must drop that state outright rather than diff it - a reused id could
    /// otherwise be misread as "unchanged" against stale data from before
    /// the reset.
    static let libraryDataDidReset = Notification.Name("LibraryDataDidReset")
    static let goToLibraryFilter = Notification.Name("GoToLibraryFilter")
    static let addTrackToPlaylist = Notification.Name("AddTrackToPlaylist")
    static let showTrackInfo = Notification.Name("ShowTrackInfo")

    static let selectPlaylist = Notification.Name("SelectPlaylist")
    static let importPlaylists = Notification.Name("ImportPlaylists")
    static let exportPlaylists = Notification.Name("ExportPlaylists")

    static let navigateToPlaylists = Notification.Name("navigateToPlaylists")

    static let playEntityTracks = Notification.Name("playEntityTracks")
    static let playPlaylistTracks = Notification.Name("playPlaylistTracks")
    static let trackTableSortChanged = Notification.Name("trackTableSortChanged")
    static let trackTableRowSizeChanged = Notification.Name("trackTableRowSizeChanged")
    static let trackFavoriteStatusChanged = Notification.Name("trackFavoriteStatusChanged")
    static let trackPlaybackHistoryChanged = Notification.Name("trackPlaybackHistoryChanged")
    static let createPlaylistFromSelection = Notification.Name("createPlaylistFromSelection")

    static let focusSearchField = Notification.Name("FocusSearchField")

    static let toggleImmersivePlayer = Notification.Name("ToggleImmersivePlayer")
    /// Opens or closes a main-window side panel; the object is its `RightSidebarContent`.
    static let toggleSidePanel = Notification.Name("ToggleSidePanel")
}

// MARK: - Icon Helpers

extension Icons {
    static func repeatIcon(for mode: RepeatMode) -> String {
        switch mode {
        case .off: return Icons.repeatFill
        case .one: return Icons.repeat1Fill
        case .all: return Icons.repeatFill
        }
    }

    static func sortIcon(for isAscending: Bool) -> String {
        isAscending ? Icons.sortAscending : Icons.sortDescending
    }

    static func defaultPlaylistIcon(for playlist: Playlist) -> String {
        if playlist.type == .smart {
            if !playlist.isUserEditable {
                switch playlist.name {
                case DefaultPlaylists.favorites: return Icons.starFill
                case DefaultPlaylists.mostPlayed: return Icons.chartUptrendFill
                case DefaultPlaylists.recentlyPlayed: return Icons.clockFill
                default: return Icons.smartPlaylist
                }
            }
            return Icons.smartPlaylist
        }
        return Icons.musicNoteList
    }
}
