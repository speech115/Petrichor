//
// PlaylistManager class
//
// This class handles all the Playlist operations done by the app, note that this file only
// contains core methods, the domain-specific logic is spread across extension files within this
// directory where each file is prefixed with `PM`.
//

import Combine
import Foundation

private struct PlaylistMembershipCacheEntry {
    let dateModified: Date
    let loadedTrackCount: Int
    let trackIDs: Set<Int64>
}

@MainActor
class PlaylistManager: ObservableObject {
    @Published var playlists: [Playlist] = []
    @Published var currentPlaylist: Playlist?
    /// The playlist name the queue was started from, for the queue's "From"
    /// line. Kept apart from `currentPlaylist`, which a one-off shuffle must
    /// clear: with it set, a row tap would jump by index into the shuffled queue.
    var queueSourceName: String?
    @Published var isShuffleEnabled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var currentQueue: [Track] = []
    @Published var currentQueueIndex: Int = -1
    @Published var currentQueueSource: QueueSource = .library
    @Published var showingCreatePlaylistModal = false
    @Published var tracksToAddToNewPlaylist: [Track] = []
    @Published var newPlaylistName = ""
    // Smart playlist editor: presented for both creating (toEdit == nil) and editing.
    @Published var showingSmartPlaylistEditor = false
    @Published var smartPlaylistToEdit: Playlist?
    // Regular playlist editor (name + song selection): presented for both creating
    // (toEdit == nil) and editing an existing playlist.
    @Published var showingRegularPlaylistEditor = false
    @Published var regularPlaylistToEdit: Playlist?

    lazy var metadataObservation = PlaylistMetadataObservation(manager: self)
    lazy var createPresentationObservation = PlaylistCreatePresentationObservation(manager: self)
    lazy var transportObservation = PlaylistTransportObservation(manager: self)
    lazy var queueObservation = PlaylistQueueObservation(manager: self)

    enum QueueSource {
        case library
        case playlist
    }

    // MARK: - Private/Internal Properties
    internal var libraryManager: LibraryManager?

    /// Smart playlists whose tracks are currently being loaded, to collapse concurrent
    /// duplicate loads (e.g. PlaylistDetailView firing onAppear + onChange together).
    /// Mutated only on the main actor.
    internal var smartPlaylistLoads: [UUID: Task<Void, Never>] = [:]
    /// Regular playlists use the same single-flight rule. A list reload can
    /// overlap its initial `.task`; both callers otherwise materialize the same
    /// track and artwork arrays at once.
    internal var regularPlaylistLoads: [UUID: Task<Void, Never>] = [:]
    internal var smartPlaylistRefreshTask: Task<Void, Never>?
    /// Monotonic epoch bumped whenever tracks relocate in the database so
    /// in-flight playlist reads cannot write pre-relocation URLs back.
    internal var relocationEpoch: UInt64 = 0

    /// Context menus ask the same membership question for every visible row.
    /// Keep one ID set per loaded playlist so those checks stay O(1) instead of
    /// walking a 1000+ track array for every row update.
    private var playlistMembershipCache: [UUID: PlaylistMembershipCacheEntry] = [:]

    // MARK: - Dependencies
    internal weak var audioPlayer: PlaybackManager?

    // MARK: - Queue writes

    /// Sole full-queue writer. `currentQueue` must stay artwork-free:
    /// assigning thousands of `Data` blobs into the `@Published` array stalls
    /// the main actor, so every entry written into it is `withoutArtwork()`.
    internal func replaceCurrentQueue(_ tracks: [Track], index: Int? = nil) {
        currentQueue = tracks.map { $0.withoutArtwork() }
        if let index {
            currentQueueIndex = index
        }
    }

    // MARK: - Initialization

    func setAudioPlayer(_ player: PlaybackManager) {
        self.audioPlayer = player
    }

    func setLibraryManager(_ manager: LibraryManager) {
        self.libraryManager = manager
        Logger.info("Library manager set, loading playlists...")
        loadPlaylists()
    }

    func playlistContainsTrack(_ track: Track, in playlist: Playlist) -> Bool {
        guard let trackID = track.trackId else { return false }

        let loadedTrackCount = playlist.tracks.count
        let cached = playlistMembershipCache[playlist.id]
        if cached?.dateModified == playlist.dateModified,
           cached?.loadedTrackCount == loadedTrackCount {
            return cached?.trackIDs.contains(trackID) ?? false
        }

        let trackIDs = playlist.type == .regular
            ? libraryManager?.databaseManager.loadPlaylistTrackIDs(playlist.id) ?? []
            : Set(playlist.tracks.compactMap(\.trackId))
        playlistMembershipCache[playlist.id] = PlaylistMembershipCacheEntry(
            dateModified: playlist.dateModified,
            loadedTrackCount: loadedTrackCount,
            trackIDs: trackIDs
        )
        return trackIDs.contains(trackID)
    }

    // MARK: - Convenience Methods

    /// Toggle favorite status for a single track
    func toggleFavorite(for track: Track, currentState: Bool? = nil) {
        let finalState: Bool?
        if let currentState = currentState {
            finalState = !currentState
        } else {
            finalState = nil
        }
        toggleFavorite(for: [track], setTo: finalState)
    }

    /// Toggle favorite status for multiple tracks
    func toggleFavorite(for tracks: [Track], setTo finalState: Bool? = nil) {
        Task {
            for track in tracks {
                let isFavorite: Bool
                if let finalState = finalState {
                    isFavorite = finalState
                } else {
                    isFavorite = !track.isFavorite
                }
                await updateTrackFavoriteStatus(track: track, isFavorite: isFavorite)
            }
        }
    }

    func updateSmartPlaylistCounts() {
        // Only auto-updating smart playlists need their count computed from criteria.
        // Frozen playlists already carry the correct count from their persisted snapshot.
        let autoSmart = playlists.filter { $0.type == .smart && ($0.smartCriteria?.autoUpdate ?? true) }
        guard let dbManager = libraryManager?.databaseManager, !autoSmart.isEmpty else { return }

        // One batched read for all counts instead of N separate awaited reads.
        Task {
            let counts = await dbManager.getSmartPlaylistTrackCounts(autoSmart)
            for (id, count) in counts {
                if let index = self.playlists.firstIndex(where: { $0.id == id }) {
                    self.playlists[index].trackCount = count
                }
            }
        }
    }
    
    /// Load all playlists from database
    func loadPlaylists() {
        guard let dbManager = libraryManager?.databaseManager else {
            return
        }
        
        let savedPlaylists = dbManager.loadAllPlaylists()
        
        let savedSmartPlaylists = savedPlaylists.filter { $0.type == .smart }
        let savedRegularPlaylists = savedPlaylists.filter { $0.type == .regular }
        
        playlists = sortPlaylists(smart: savedSmartPlaylists, regular: savedRegularPlaylists)

        updateSmartPlaylistCounts()
    }
    
    /// Ensure tracks are loaded for a playlist. Rows are list rows: the
    /// display-size artwork pass is skipped. Only the first four album
    /// thumbnails are filled for a possible header mosaic; visible rows load
    /// their own thumbnails. Reads stay off the main thread; every access to
    /// `playlists` is isolated via `MainActor.run` (mirrors
    /// `loadSmartPlaylistTracks`). `nonisolated` so the read and the row
    /// decoding (1000+ rows) run off the main actor; the class is `@MainActor`.
    nonisolated func loadPlaylistTracks(for playlistId: UUID) async {
        while !Task.isCancelled {
            let state = await MainActor.run {
                nextRegularPlaylistLoad(for: playlistId)
            }
            guard let task = state.task else { return }
            await task.value
            let shouldRetry = await MainActor.run {
                relocationEpoch != state.epoch
                    && (playlists.first { $0.id == playlistId }?.tracks.isEmpty == true)
            }
            if !shouldRetry { return }
        }
    }

    private func nextRegularPlaylistLoad(for playlistId: UUID) -> (task: Task<Void, Never>?, epoch: UInt64) {
        if let pending = regularPlaylistLoads[playlistId] {
            return (pending, relocationEpoch)
        }
        guard let dbManager = libraryManager?.databaseManager,
              let playlist = playlists.first(where: { $0.id == playlistId }),
              playlist.type == .regular, playlist.tracks.isEmpty else {
            return (nil, relocationEpoch)
        }
        let expectedEpoch = relocationEpoch
        let task = Task { @MainActor in
            let tracks = await Task.detached(priority: .userInitiated) {
                var rows = dbManager.loadTracksForPlaylist(playlistId, populateArtwork: false)
                dbManager.populateAlbumArtworkThumbnailsForTracks(&rows, limit: 4)
                return rows
            }.value
            guard !Task.isCancelled, relocationEpoch == expectedEpoch else {
                if relocationEpoch == expectedEpoch {
                    regularPlaylistLoads[playlistId] = nil
                }
                return
            }
            if let index = playlists.firstIndex(where: { $0.id == playlistId }),
               playlists[index].dateModified == playlist.dateModified {
                playlists[index].tracks = tracks
            }
            regularPlaylistLoads[playlistId] = nil
        }
        regularPlaylistLoads[playlistId] = task
        return (task, expectedEpoch)
    }

    /// Get tracks for a playlist, loading them if needed. Async: the load
    /// path is the same `loadPlaylistTracks` used by the list screens, which
    /// never pulls the display-size artwork BLOBs (export and automation
    /// only need the file URLs).
    func getPlaylistTracks(_ playlist: Playlist) async -> [Track] {
        if playlist.type == .smart {
            // Smart playlists are already handled differently
            return playlist.tracks
        }
        
        // For regular playlists, load tracks if not already loaded
        if playlist.tracks.isEmpty {
            await loadPlaylistTracks(for: playlist.id)
        }
        
        return playlists.first { $0.id == playlist.id }?.tracks ?? []
    }
    
    /// Sort playlists: smart playlists first (by dateCreated), then regular playlists (by sortOrder, dateCreated as tiebreaker)
    func sortPlaylists(smart: [Playlist], regular: [Playlist]) -> [Playlist] {
        let sortedSmart = smart.sorted { $0.dateCreated < $1.dateCreated }
        let sortedRegular = regular.sorted {
            $0.sortOrder == $1.sortOrder ? $0.dateCreated < $1.dateCreated : $0.sortOrder < $1.sortOrder
        }
        return sortedSmart + sortedRegular
    }

    /// Reorder user playlists and persist the new order
    func reorderPlaylists(_ reorderedPlaylists: [Playlist]) {
        guard let dbManager = libraryManager?.databaseManager else { return }

        playlists = reorderedPlaylists

        Task {
            do {
                try await dbManager.updatePlaylistsOrder(reorderedPlaylists)
            } catch {
                Logger.error("Failed to reorder playlists: \(error)")
            }
        }
    }
}
