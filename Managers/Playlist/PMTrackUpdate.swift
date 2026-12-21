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

    func reconcileRelocatedTracks(reloadingInterruptedLoads: Bool = false) {
        let interrupted: (regularIDs: [UUID], smartPlaylists: [Playlist]) = reloadingInterruptedLoads
            ? interruptInFlightPlaylistLoads()
            : ([], [])
        let trackIds = collectLoadedTrackIDs()
        if !trackIds.isEmpty {
            applyRelocatedTracks(for: trackIds)
        }
        for playlistID in interrupted.regularIDs {
            Task { await self.loadPlaylistTracks(for: playlistID) }
        }
        for playlist in interrupted.smartPlaylists {
            Task { await self.loadSmartPlaylistTracks(playlist) }
        }
    }

    private func interruptInFlightPlaylistLoads() -> (regularIDs: [UUID], smartPlaylists: [Playlist]) {
        relocationEpoch &+= 1
        smartPlaylistRefreshTask?.cancel()
        smartPlaylistRefreshTask = nil
        return (drainInterruptedRegularLoads(), drainInterruptedSmartLoads())
    }

    private func drainInterruptedRegularLoads() -> [UUID] {
        let ids = regularPlaylistLoads.compactMap { playlistID, task -> UUID? in
            task.cancel()
            guard let playlist = playlists.first(where: { $0.id == playlistID }),
                  playlist.tracks.isEmpty else {
                return nil
            }
            return playlistID
        }
        regularPlaylistLoads.removeAll()
        return ids
    }

    private func drainInterruptedSmartLoads() -> [Playlist] {
        let list = smartPlaylistLoads.compactMap { playlistID, task -> Playlist? in
            task.cancel()
            guard let playlist = playlists.first(where: { $0.id == playlistID }),
                  playlist.tracks.isEmpty else {
                return nil
            }
            return playlist
        }
        smartPlaylistLoads.removeAll()
        return list
    }

    private func collectLoadedTrackIDs() -> Set<Int64> {
        var trackIds = Set(currentQueue.compactMap(\.trackId))
        if let currentTrackId = audioPlayer?.currentTrack?.trackId {
            trackIds.insert(currentTrackId)
        }
        if let audioPlayer {
            trackIds.formUnion(audioPlayer.mirror.compactMap(\.track.trackId))
            trackIds.formUnion(audioPlayer.unmirroredTracks.values.compactMap(\.trackId))
        }
        if let currentPlaylist {
            trackIds.formUnion(currentPlaylist.tracks.compactMap(\.trackId))
        }
        for playlist in playlists where !playlist.tracks.isEmpty {
            trackIds.formUnion(playlist.tracks.compactMap(\.trackId))
        }
        return trackIds
    }

    private func applyRelocatedTracks(for trackIds: Set<Int64>) {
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
        audioPlayer?.updateMirroredTracks(using: tracksById)

        if var activePlaylist = currentPlaylist, !activePlaylist.tracks.isEmpty {
            reconcileTracks(&activePlaylist.tracks, using: tracksById)
            currentPlaylist = activePlaylist
        }
        for playlistIndex in playlists.indices where !playlists[playlistIndex].tracks.isEmpty {
            reconcileTracks(&playlists[playlistIndex].tracks, using: tracksById)
        }
    }

    private func reconcileTracks(_ tracks: inout [Track], using tracksById: [Int64: Track]) {
        for index in tracks.indices {
            let existing = tracks[index]
            guard let trackId = existing.trackId,
                  var relocatedTrack = tracksById[trackId] else { continue }
            relocatedTrack.albumArtworkData = existing.albumArtworkData
            relocatedTrack.albumArtworkThumbnail = existing.albumArtworkThumbnail
            tracks[index] = relocatedTrack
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
