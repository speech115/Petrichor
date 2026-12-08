//
// PlaylistManager class extension
//
// This extension contains methods for updating individual tracks based on user
// interaction events like marking as favorite, play count, last played, etc.
// The methods internally also use DatabaseManager methods to work with database.
//

import Foundation
import GRDB

extension PlaylistManager {
    var playbackJournal: (any PlaybackJournal)? {
        AppCoordinator.shared?.playbackJournal
    }

    func reconcileRelocatedTracks() {
        var trackIds = Set(currentQueue.compactMap(\.trackId))
        if let currentTrackId = audioPlayer?.currentTrack?.trackId {
            trackIds.insert(currentTrackId)
        }
        guard !trackIds.isEmpty else { return }

        let relocatedTracks = libraryManager?.databaseManager.getTracks(byIds: Array(trackIds)) ?? []
        let tracksById = Dictionary(uniqueKeysWithValues: relocatedTracks.compactMap { track in
            track.trackId.map { ($0, track) }
        })
        for index in currentQueue.indices {
            guard let trackId = currentQueue[index].trackId,
                  let relocatedTrack = tracksById[trackId] else { continue }
            currentQueue[index] = relocatedTrack
        }

        if let currentTrack = audioPlayer?.currentTrack,
           let trackId = currentTrack.trackId,
           var relocatedTrack = tracksById[trackId] {
            // List copies arrive without artwork; keep what the player already loaded.
            relocatedTrack.albumArtworkData = currentTrack.albumArtworkData
            relocatedTrack.albumArtworkThumbnail = currentTrack.albumArtworkThumbnail
            audioPlayer?.currentTrack = relocatedTrack
        }
    }

    func updateTrackFavoriteStatus(track: Track, isFavorite: Bool) async {
        guard let trackId = track.trackId else {
            Logger.error("Cannot update favorite - track has no database ID")
            return
        }
        guard let dbManager = libraryManager?.databaseManager else { return }

        let updatedTrack = track.withFavoriteStatus(isFavorite)
        do {
            try await dbManager.updateTrackFavoriteStatus(trackId: trackId, isFavorite: isFavorite)
            Logger.info("Updated favorite status for track: \(track.title) to \(isFavorite)")

            playbackJournal?.favoriteChanged(
                relativePath: LibraryPathStore.storedPath(for: track.url),
                value: isFavorite,
                at: Date()
            )
            await handleTrackPropertyUpdate(updatedTrack)
            NotificationCenter.default.post(
                name: .trackFavoriteStatusChanged,
                object: nil,
                userInfo: ["track": updatedTrack]
            )
            refreshFavoritesSmartPlaylist()
        } catch {
            Logger.error("Failed to update favorite status: \(error)")
        }
    }

    private func refreshFavoritesSmartPlaylist() {
        guard let favoritesIndex = playlists.firstIndex(where: {
            $0.name == DefaultPlaylists.favorites && $0.type == .smart
        }) else { return }
        let favorites = playlists[favoritesIndex]
        Task.detached(priority: .background) { [weak self] in
            await self?.loadSmartPlaylistTracks(favorites)
        }
    }

    /// Update play count for a track
    func incrementPlayCount(for track: Track) {
        Task { [weak self] in
            await self?.performIncrementPlayCount(for: track)
        }
    }

    private func performIncrementPlayCount(for track: Track) async {
        guard let trackId = track.trackId else {
            Logger.error("Cannot update play count - track has no database ID")
            return
        }
        guard let dbManager = libraryManager?.databaseManager else {
            Logger.error("Cannot update play count - no database manager")
            return
        }

        do {
            let lastPlayedDate = Date()
            guard let newPlayCount = try await dbManager.incrementPlayCount(
                trackId: trackId,
                lastPlayedDate: lastPlayedDate
            ) else { return }

            Logger.info("Incremented play count for track: \(track.title) (now: \(newPlayCount))")
            playbackJournal?.trackPlayed(
                relativePath: LibraryPathStore.storedPath(for: track.url),
                at: lastPlayedDate
            )
            updateSmartPlaylistCounts()
            NotificationCenter.default.post(name: .trackPlaybackHistoryChanged, object: nil)

            // Non-detached Task keeps main-actor isolation while lowering priority.
            Task(priority: .background) { [weak self] in
                await self?.refreshPlayHistorySmartPlaylists()
            }
        } catch {
            Logger.error("Failed to update play count: \(error)")
        }
    }

    private func refreshPlayHistorySmartPlaylists() async {
        for playlist in playlists where playlist.type == .smart && !playlist.isUserEditable {
            if playlist.name == DefaultPlaylists.mostPlayed ||
                playlist.name == DefaultPlaylists.recentlyPlayed {
                await loadSmartPlaylistTracks(playlist)
            }
        }
    }

    /// Handle track property updates to refresh smart playlists and other dependent data
    internal func handleTrackPropertyUpdate(_ track: Track) async {
        // Update current queue if the track is in it
        if let queueIndex = self.currentQueue.firstIndex(where: { $0.trackId == track.trackId }) {
            self.currentQueue[queueIndex] = track.withoutArtwork()
        }

        // Update current track if it's the one being updated
        if let currentTrack = audioPlayer?.currentTrack, currentTrack.trackId == track.trackId {
            // List copies arrive without artwork; keep what the player already loaded.
            var updatedTrack = track
            updatedTrack.albumArtworkData = currentTrack.albumArtworkData
            updatedTrack.albumArtworkThumbnail = currentTrack.albumArtworkThumbnail
            self.audioPlayer?.currentTrack = updatedTrack
        }
    }
}
