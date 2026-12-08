//
// SpotlightRouter (iOS)
//
// Turns a CoreSpotlight search-result identifier into the Home stack
// destination that shows it. Called from ContentView's
// `.onContinueUserActivity(CSSearchableItemActionType)` handler.
//
// Identifiers mirror SpotlightIndexer: `track:<id>` opens the track's album
// page (never autoplay - tapping a search result must not suddenly start
// audio), `album:<albumId>` opens the album page, `artist:<name>` opens the
// artist page. A track without an album, or an album that no longer exists,
// falls back to the all-tracks list.
//

import Foundation

@MainActor
enum SpotlightRouter {
    static func destination(for identifier: String, libraryManager: LibraryManager) -> LibraryDestination? {
        guard let (domain, value) = split(identifier) else { return nil }

        switch domain {
        case SpotlightDomain.track:
            return trackDestination(for: value, libraryManager: libraryManager)
        case SpotlightDomain.album:
            guard let albumId = Int64(value) else { return nil }
            return albumDestination(forAlbumId: albumId, libraryManager: libraryManager)
        case SpotlightDomain.artist:
            return .artist(name: value)
        default:
            return nil
        }
    }

    private static func trackDestination(
        for value: String,
        libraryManager: LibraryManager
    ) -> LibraryDestination? {
        guard let trackId = Int64(value),
              let track = libraryManager.databaseManager.getTracks(byIds: [trackId]).first else {
            return nil
        }
        guard let albumId = track.albumId else { return .allTracks }
        return albumDestination(forAlbumId: albumId, libraryManager: libraryManager)
    }

    private static func albumDestination(
        forAlbumId albumId: Int64,
        libraryManager: LibraryManager
    ) -> LibraryDestination {
        guard let album = albumEntity(forAlbumId: albumId, libraryManager: libraryManager) else {
            return .allTracks
        }
        return .album(album)
    }

    /// "track:42" -> ("track", "42"); a colon inside the value (artist names)
    /// is preserved because only the first separator is split off.
    private static func split(_ identifier: String) -> (domain: String, value: String)? {
        guard let colon = identifier.firstIndex(of: ":") else { return nil }
        let domain = String(identifier[..<colon])
        let value = String(identifier[identifier.index(after: colon)...])
        return (domain, value)
    }

    /// Same lookup order as `LibraryNavigation.albumEntity(for:)`: the
    /// in-memory entity cache first, then the database
    /// (a search result may reference an album not in the in-memory cache).
    private static func albumEntity(forAlbumId albumId: Int64, libraryManager: LibraryManager) -> AlbumEntity? {
        if let cached = libraryManager.albumEntities.first(where: { $0.albumId == albumId }) {
            return cached
        }
        return libraryManager.databaseManager.getAlbumEntities()
            .first { $0.albumId == albumId }
    }
}
