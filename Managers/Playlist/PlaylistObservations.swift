//
// Narrow observations of PlaylistManager
//
// Each screen subscribes to the slice of `PlaylistManager` it renders, so a
// queue edit does not redraw the playlist catalog and the reverse. Every
// slice is bound with `assign(to:)`, which ends with the observation.
//

import Combine
import Foundation

/// Narrow publisher for screens that render the playlist catalog (names, counts,
/// covers, order) and must not redraw when a playlist's lazy `.tracks` array
/// hydrates or when queue/shuffle/repeat/modal state changes.
@MainActor
final class PlaylistMetadataObservation: ObservableObject {
    @Published private(set) var playlists: [Playlist] = []

    init(manager: PlaylistManager) {
        manager.$playlists
            .removeDuplicates(by: Self.sameCatalogMetadata)
            .assign(to: &$playlists)
    }

    nonisolated static func sameCatalogMetadata(_ lhs: [Playlist], _ rhs: [Playlist]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            guard left.id == right.id,
                  left.name == right.name,
                  left.type == right.type,
                  left.trackCount == right.trackCount,
                  left.dateModified == right.dateModified,
                  left.sortOrder == right.sortOrder,
                  left.isUserEditable == right.isUserEditable,
                  left.isContentEditable == right.isContentEditable,
                  left.coverArtworkData?.count == right.coverArtworkData?.count
            else { return false }
        }
        return true
    }
}

/// Narrow publisher for one open playlist detail screen. Ignores lazy track
/// loads and edits on every other playlist in the catalog.
@MainActor
final class SinglePlaylistObservation: ObservableObject {
    @Published private(set) var playlist: Playlist?

    init(playlistID: UUID, manager: PlaylistManager) {
        manager.$playlists
            .map { playlists in playlists.first { $0.id == playlistID } }
            .removeDuplicates(by: Self.samePlaylist)
            .assign(to: &$playlist)
    }

    nonisolated static func samePlaylist(_ lhs: Playlist?, _ rhs: Playlist?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (left?, right?):
            guard left.id == right.id,
                  left.name == right.name,
                  left.type == right.type,
                  left.dateModified == right.dateModified,
                  left.trackCount == right.trackCount,
                  left.tracks.count == right.tracks.count,
                  left.coverArtworkData?.count == right.coverArtworkData?.count,
                  left.isUserEditable == right.isUserEditable,
                  left.isContentEditable == right.isContentEditable
            else { return false }
            return left.tracks.elementsEqual(right.tracks) {
                $0.id == $1.id
                    && $0.isFavorite == $1.isFavorite
                    && $0.url == $1.url
                    && $0.title == $1.title
                    && $0.artist == $1.artist
                    && $0.albumId == $1.albumId
                    && $0.trackNumber == $1.trackNumber
                    && $0.duration == $1.duration
                    && $0.displayArtwork?.count == $1.displayArtwork?.count
            }
        default:
            return false
        }
    }
}

/// Narrow publisher for the root create-playlist sheet. ContentView used to
/// observe all of PlaylistManager just to present this one modal, causing every
/// queue mutation to rebuild the entire tab hierarchy.
@MainActor
final class PlaylistCreatePresentationObservation: ObservableObject {
    @Published private(set) var isPresented = false
    @Published private(set) var playlistName = ""
    @Published private(set) var tracksToAdd: [Track] = []

    init(manager: PlaylistManager) {
        manager.$showingCreatePlaylistModal.assign(to: &$isPresented)
        manager.$newPlaylistName.assign(to: &$playlistName)
        manager.$tracksToAddToNewPlaylist.assign(to: &$tracksToAdd)
    }
}

/// Narrow publisher for transport controls. Queue and catalog mutations do not
/// invalidate the play/pause row just to keep these two mode glyphs current.
@MainActor
final class PlaylistTransportObservation: ObservableObject {
    @Published private(set) var isShuffleEnabled = false
    @Published private(set) var repeatMode = RepeatMode.off

    init(manager: PlaylistManager) {
        manager.$isShuffleEnabled.removeDuplicates().assign(to: &$isShuffleEnabled)
        manager.$repeatMode.removeDuplicates().assign(to: &$repeatMode)
    }
}

/// Narrow publisher for the queue panel. Playlist catalog, modal, shuffle and
/// repeat publications stay outside this observation boundary.
@MainActor
final class PlaylistQueueObservation: ObservableObject {
    @Published private(set) var currentQueue: [Track] = []
    @Published private(set) var currentQueueIndex = -1

    init(manager: PlaylistManager) {
        manager.$currentQueue.assign(to: &$currentQueue)
        manager.$currentQueueIndex.removeDuplicates().assign(to: &$currentQueueIndex)
    }
}
