//
// PlaylistDetailSections (iOS)
//
// Row builders, editing actions, track loading, and playback helpers for
// PlaylistDetailScreen.
//

import SwiftUI

extension PlaylistDetailScreen {
    // MARK: - Editing

    func canEditContent(_ playlist: Playlist) -> Bool {
        playlist.type == .regular && playlist.isContentEditable
    }

    /// The manager persists positions and reorders its own rows, which this
    /// screen renders through `initialRows`.
    func move(_ offsets: IndexSet, to destination: Int, in playlist: Playlist) {
        var ordered = playlist.tracks
        ordered.move(fromOffsets: offsets, toOffset: destination)
        let orderedIDs = ordered.compactMap(\.trackId)
        Task { await playlistManager.applyPlaylistTrackOrder(playlistID: playlist.id, orderedTrackIds: orderedIDs) }
    }

    func remove(_ offsets: IndexSet, from playlist: Playlist) {
        let removed = offsets.compactMap { playlist.tracks.indices.contains($0) ? playlist.tracks[$0] : nil }
        guard !removed.isEmpty else { return }
        Task { await playlistManager.removeTracksFromPlaylist(tracks: removed, playlistID: playlist.id) }
    }

    // MARK: - Track List

    func playlistTrackRow(_ track: Track, playlist: Playlist, isFavorites: Bool) -> some View {
        Group {
            if missingPaths.contains(track.url.path) {
                MissingTrackRow(track: track)
                    .songRowListStyle()
            } else {
                TrackRow(
                    track: track,
                    onPlay: { play(track, in: playlist) },
                    playlistManager: playlistManager,
                    libraryManager: libraryManager,
                    playbackManager: playbackManager,
                    menuContext: .playlist(playlist)
                )
                .equatable()
                .songRowListStyle()
            }
        }
        // Favorites keeps its page color under the songs, as in Music; other
        // playlists keep the system row background over their wash.
        .listRowBackground(isFavorites ? Color.clear : nil)
    }

    // MARK: - Header

    func header(_ playlist: Playlist, isFavorites: Bool, tracks: [Track]) -> some View {
        PlaylistDetailHeaderView(
            playlist: playlist,
            isFavorites: isFavorites,
            tracks: tracks,
            subtitle: subtitle(playlist),
            heroScroll: heroScroll,
            onPlayAll: { playAll(playlist, tracks: tracks) },
            onShuffleAll: { shuffleAll(playlist, tracks: tracks) }
        )
    }

    /// The live playlist rows, narrowed to the find text. Nil until a
    /// playlist that has songs has loaded them, so the screen loads first.
    func rows(_ playlist: Playlist) -> [Track]? {
        if playlist.tracks.isEmpty && playlist.trackCount > 0 { return nil }
        return isFinding ? PlaylistFind.filter(playlist.tracks, query: findText) : playlist.tracks
    }

    /// Favorites opens as Music's Favorite Songs page: the star alone, large,
    /// on a page the color of its tile, instead of a framed cover.
    /// Direct O(1) check — never runs `PlaylistSource` regex/string matching.
    func isFavorites(_ playlist: Playlist) -> Bool {
        playlist.type == .smart && playlist.name == DefaultPlaylists.favorites
    }

    /// "N songs" plus the total duration once tracks are loaded, mirroring the macOS header.
    private func subtitle(_ playlist: Playlist) -> String {
        let count = TrackCountText.songs(playlist.trackCount)
        if playlist.trackCount > 0, !playlist.tracks.isEmpty {
            return "\(count) • \(playlist.formattedTotalDuration)"
        }
        return count
    }

    // MARK: - Loading

    func tracksTaskID(_ playlist: Playlist) -> String {
        "\(playlistID)-\(playlist.dateModified.timeIntervalSince1970)"
    }

    func loadTracks(_ playlist: Playlist) async -> [Track] {
        if playlist.tracks.isEmpty {
            if playlist.type == .smart {
                await playlistManager.loadSmartPlaylistTracks(playlist)
            } else {
                await playlistManager.loadPlaylistTracks(for: playlist.id)
            }
        }
        return playlistManager.playlists.first { $0.id == playlistID }?.tracks ?? []
    }

    /// Computes which track files are missing from disk. One cheap pass over
    /// the list on open and on every track-set change, so a returned file
    /// revives its row without any reordering. Path building happens inside
    /// the detached task so the main thread never walks the track list.
    func refreshMissingFiles() async {
        let tracks = playlist?.tracks ?? []
        guard !tracks.isEmpty else {
            if !missingPaths.isEmpty { missingPaths = [] }
            return
        }

        // Wait past the navigation zoom transition so disk `stat()` calls never
        // contend with first-frame layout and cell creation.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }

        let missing = await Task.detached(priority: .background) {
            Set(tracks.map(\.url.path).filter { !FileManager.default.fileExists(atPath: $0) })
        }.value

        guard !Task.isCancelled, missingPaths != missing else { return }
        missingPaths = missing
    }

    // MARK: - Playback

    private func play(_ track: Track, in playlist: Playlist) {
        playlistManager.play(track, source: .playlist(playlist))
    }

    func playAll(_ playlist: Playlist, tracks: [Track]) {
        guard let first = tracks.first else { return }
        playlistManager.play(first, source: .playlist(playlist))
    }

    private func shuffleAll(_ playlist: Playlist, tracks: [Track]) {
        playlistManager.playTrackShuffled(tracks)
        playlistManager.currentQueueSource = .playlist
        playlistManager.queueSourceName = playlist.name
    }
}
