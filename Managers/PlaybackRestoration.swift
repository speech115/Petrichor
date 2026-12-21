import Foundation

extension PlaybackManager {
    // MARK: - Player State Management

    func restoreUIState(_ uiState: PlaybackUIState) {
        var tempTrack = Track(url: URL(fileURLWithPath: "/restored"))
        tempTrack.title = uiState.trackTitle
        tempTrack.artist = uiState.trackArtist
        tempTrack.album = uiState.trackAlbum
        tempTrack.albumId = uiState.albumId
        tempTrack.albumArtworkData = uiState.artworkData
        tempTrack.duration = uiState.trackDuration

        currentTrack = tempTrack
        restoredPosition = uiState.playbackPosition
        volume = uiState.volume

        if tempTrack.albumArtworkData == nil, uiState.albumId != nil || uiState.trackId != nil {
            enrichRestoredTileArtwork(
                albumId: uiState.albumId,
                trackId: uiState.trackId,
                identity: tempTrack.id
            )
        }
    }

    private func enrichRestoredTileArtwork(albumId: Int64?, trackId: Int64?, identity: Track.ID) {
        artworkEnrichmentTask?.cancel()
        let database = libraryManager.databaseManager
        artworkEnrichmentTask = Task { @MainActor [weak self] in
            let artwork = await Task.detached(priority: .userInitiated) {
                database.getArtworkData(albumId: albumId, trackId: trackId)
            }.value
            guard !Task.isCancelled,
                  let self,
                  var current = self.currentTrack,
                  current.id == identity else { return }
            if let artwork {
                current.albumArtworkData = artwork
                self.currentTrack = current
            } else {
                self.nowPlayingArtwork.artworkResolved(for: identity, artwork: nil)
            }
        }
    }

    func prepareTrackForRestoration(_ track: Track, at position: Double) {
        Task {
            do {
                guard let fullTrack = try await track.fullTrack(using: libraryManager.databaseManager.dbQueue) else {
                    await MainActor.run {
                        Logger.error("Failed to fetch track data for restoration")
                        self.abandonPendingPlayOnRestore()
                    }
                    return
                }
                await MainActor.run {
                    self.applyRestoredTrack(track, fullTrack: fullTrack, at: position)
                }
            } catch {
                await MainActor.run {
                    Logger.error("Failed to prepare track for restoration: \(error)")
                    self.abandonPendingPlayOnRestore()
                }
            }
        }
    }

    private func applyRestoredTrack(_ track: Track, fullTrack: FullTrack, at position: Double) {
        // The user started something while this fetch ran: that
        // session wins over the saved one (I-3.3, D-2).
        guard !hasEngineSession else { return }
        currentTrack = track
        currentFullTrack = fullTrack
        restoredPosition = position
        currentTime = position
        enrichCurrentTrackArtwork(track, publishingMetadata: false)

        if pendingStart == .playWhenLoaded {
            // Play was pressed while this fetch was in flight; honor it now
            pendingStart = .none
            startPlayback(of: fullTrack, lightweightTrack: track)
        } else {
            isPlaying = false
        }

        Logger.info("Prepared track for restoration at position: \(position)")
    }

    /// Whether the engine holds a session started since launch (a tap, Play
    /// on the restored track). Restoration never overrides one.
    var hasEngineSession: Bool {
        currentEntryId != nil
    }

    /// Drops the temporary tile `restoreUIState` showed, once restoration
    /// ends without a real track to put behind it (I-3.1). Leaves a real
    /// track alone.
    func dropRestoredTile() {
        abandonPendingPlayOnRestore()
        guard !hasEngineSession, currentTrack?.trackId == nil else { return }
        currentTrack = nil
    }

    /// Resets a latched play when the restore it was waiting on failed.
    func abandonPendingPlayOnRestore() {
        guard pendingStart == .playWhenLoaded else { return }
        pendingStart = .none
        isPlaying = false
    }

    // MARK: - Now Playing & Artwork

    /// Feeds the engine the metadata for its system Now Playing tile. Called only
    /// when the engine adopts a new entry; it keeps elapsed and rate current itself.
    func publishNowPlayingMetadata(for track: Track) {
        // Adoption may have loaded the cover already.
        let loaded = currentTrack?.id == track.id ? currentTrack?.artworkData : nil
        if let artwork = track.artworkData ?? loaded {
            setNowPlayingMetadata(for: track, artworkData: artwork)
            return
        }
        // No tile without its cover: the system tile keeps the previous track
        // until the load says what this one shows, or that it has none.
        enrichCurrentTrackArtwork(track, publishingMetadata: true)
    }

    /// Queue entries are stored without artwork. Loads the cover for the light
    /// `track` and attaches it to `currentTrack`; restoration needs it too,
    /// because a restored track sits paused with no engine entry to trigger it.
    func enrichCurrentTrackArtwork(_ track: Track, publishingMetadata: Bool) {
        artworkEnrichmentTask?.cancel()
        guard track.artworkData == nil else { return }
        let database = libraryManager.databaseManager
        let albumId = track.albumId
        let trackId = track.trackId
        let identity = track.id

        artworkEnrichmentTask = Task { @MainActor [weak self] in
            // Someone is looking at a held cover while this runs.
            let artwork = await Task.detached(priority: .userInitiated) {
                database.getArtworkData(albumId: albumId, trackId: trackId)
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.currentTrack?.id == identity else { return }
            self.applyResolvedArtwork(artwork, for: track, identity: identity, publishingMetadata: publishingMetadata)
        }
    }

    private func applyResolvedArtwork(
        _ artwork: Data?,
        for track: Track,
        identity: Track.ID,
        publishingMetadata: Bool
    ) {
        guard let artwork else {
            // No cover: the held one gives way to the placeholder.
            nowPlayingArtwork.artworkResolved(for: identity, artwork: nil)
            if publishingMetadata {
                setNowPlayingMetadata(for: currentTrack ?? track, artworkData: nil)
            }
            return
        }

        var enriched = currentTrack ?? track
        enriched.albumArtworkData = artwork
        currentTrack = enriched
        if publishingMetadata {
            setNowPlayingMetadata(for: enriched, artworkData: artwork)
        }
    }

    private func setNowPlayingMetadata(for track: Track, artworkData: Data?) {
        audioPlayer.setNowPlayingMetadata(
            NowPlayingMetadata(
                title: track.title,
                artist: track.displayArtist,
                albumTitle: track.album,
                albumArtist: track.albumArtist,
                genre: track.genre,
                artworkData: artworkData
            )
        )
    }
}
