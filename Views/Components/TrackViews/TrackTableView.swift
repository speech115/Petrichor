import SwiftUI

struct TrackTableView: View {
    let tracks: [Track]
    let playlistID: UUID?
    let entityID: UUID?
    var layout: TrackTableLayout = .standard
    /// False leaves the "#" column blank: the tags' numbers aren't real track numbers.
    var showsTrackNumbers = true
    let onPlayTrack: (Track) -> Void
    let contextMenuItems: ([Track], PlaybackManager) -> [ContextMenuItem]
    @Binding var sortOrder: [KeyPathComparator<Track>]
    @Binding var tableRowSize: TableRowSize
    /// See `TrackTable`: a page header the whole page scrolls with.
    var pageHeader: AnyView?
    var pageFooter: AnyView?

    @EnvironmentObject var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager
    @EnvironmentObject var libraryManager: LibraryManager

    @State var selection: Set<Track.ID> = []
    @State var sortedTracks: [Track] = []
    @State var trackFavorites: [Int64: Bool] = [:]
    @State var favoritesRevision = 0

    @State var isCustomSort = false
    @State var sortGeneration = 0

    /// Album rows carry no artwork: the cover is already in the page header.
    private var rowSize: TableRowSize {
        layout == .album ? .compact : tableRowSize
    }

    private func isCurrentTrack(_ track: Track) -> Bool {
        guard let currentTrack = playbackManager.currentTrack else { return false }
        if let currentId = currentTrack.trackId, let trackId = track.trackId {
            return currentId == trackId
        }
        return currentTrack.url.path == track.url.path
    }

    private func isFavorite(_ track: Track) -> Bool {
        guard let trackId = track.trackId else { return track.isFavorite }
        return trackFavorites[trackId] ?? track.isFavorite
    }

    var body: some View {
        tableContent
            .onChange(of: sortOrder) { oldValue, newValue in
                handleSortOrderChange(oldValue: oldValue, newValue: newValue)
            }
            .onChange(of: tracks) { _, newTracks in
                handleTracksChange(newTracks)
            }
            .onAppear { initializeSortedTracks() }
            // A playlist page keeps this table when another playlist opens; the
            // new tracks arrive through `onChange(of: tracks)`.
            .onChange(of: playlistID) { selection = [] }
            .onReceive(NotificationCenter.default.publisher(for: .playEntityTracks)) {
                handlePlayEntityNotification($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .playPlaylistTracks)) {
                handlePlayPlaylistNotification($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackTableSortChanged)) {
                handleSortChangedNotification($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackTableRowSizeChanged)) {
                handleRowSizeChangedNotification($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackFavoriteStatusChanged)) {
                handleTrackFavoriteStatusChanged($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .createPlaylistFromSelection)) { _ in
                createPlaylistFromSelection()
            }
    }

    private var tableContent: some View {
        TrackTable(
            listID: playlistID ?? entityID,
            tracks: sortedTracks,
            selection: $selection,
            sortOrder: $sortOrder,
            isCustomSort: isCustomSort,
            layout: layout,
            rowSize: rowSize,
            showsTrackNumbers: showsTrackNumbers,
            database: libraryManager.databaseManager,
            currentTrack: playbackManager.currentTrack,
            isPlaying: playbackManager.isPlaying,
            favoritesRevision: favoritesRevision,
            isFavorite: isFavorite,
            onPlayTrack: handlePlayTrack,
            onTogglePlayPause: { playbackManager.togglePlayPause() },
            onPrimaryAction: handleDoubleTap,
            onToggleFavorite: { track, favorite in
                playlistManager.toggleFavorite(for: track, currentState: favorite)
            },
            contextMenuItems: { contextMenuItems($0, playbackManager) },
            pageHeader: pageHeader,
            pageFooter: pageFooter
        )
    }

    private func initializeSortedTracks() {
        if let playlistID, PlaylistSortPreferences.preference(for: playlistID)?.field == .custom {
            isCustomSort = true
            sortGeneration &+= 1
            sortedTracks = tracks
            return
        }

        if entityID != nil || playlistID != nil {
            performBackgroundSort(with: sortOrder)
            return
        }

        if let savedSort = UserDefaults.standard.dictionary(forKey: "trackTableSortOrder"),
           let key = savedSort["key"] as? String,
           let ascending = savedSort["ascending"] as? Bool,
           let field = TrackSortField.from(storageKey: key) {
            let comparator = field.getComparator(ascending: ascending)
            sortOrder = [comparator]
            performBackgroundSort(with: [comparator])
            return
        }

        let defaultComparator = KeyPathComparator(\Track.title, order: .forward)
        sortOrder = [defaultComparator]
        performBackgroundSort(with: [defaultComparator])
    }

    private func handleDoubleTap(on track: Track) {
        if isCurrentTrack(track) {
            playbackManager.togglePlayPause()
        } else {
            handlePlayTrack(track)
        }
    }

    private func handlePlayTrack(_ track: Track) {
        playlistManager.playTrack(track, fromTracks: sortedTracks)

        if let playlistID,
           let playlist = playlistManager.playlists.first(where: { $0.id == playlistID }) {
            playlistManager.currentPlaylist = playlist
            playlistManager.queueSourceName = playlist.name
            playlistManager.currentQueueSource = .playlist
        } else {
            playlistManager.currentQueueSource = .library
        }
    }

    private func createPlaylistFromSelection() {
        guard !selection.isEmpty else { return }
        let selectedTracks = sortedTracks.filter { selection.contains($0.id) }
        if !selectedTracks.isEmpty {
            playlistManager.showCreatePlaylistModal(with: selectedTracks)
        }
    }
}
