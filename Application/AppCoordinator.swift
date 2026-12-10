//
// AppCoordinator class
//
// This class handles playback initialization & state saving and restoration based on library updates.
//

import Combine
import SwiftUI

@MainActor
class AppCoordinator: ObservableObject {
    // MARK: - Managers

    private(set) static var shared: AppCoordinator?
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    /// Fifth seam: this device's listen/favorite journal for the other device.
    let playbackJournal: any PlaybackJournal

    var hadFoldersAtStartup: Bool = false
    let playbackStateKey = "SavedPlaybackState"
    let playbackUIStateKey = "SavedPlaybackUIState"
    nonisolated static let playbackPositionKey = "SavedPlaybackPosition"

    struct PlaybackPositionMark: Codable, Sendable {
        let trackId: Int64
        let position: Double
    }

    var isRestoringPlayback = false
    var libraryObserver: NSObjectProtocol?

    private var persistenceObservers: Set<AnyCancellable> = []
    private var positionMarkTimer: AnyCancellable?
    private var snapshotWrite: Task<Void, Never>?
    nonisolated static let positionMarkInterval: TimeInterval = 15
    var isPositionMarkTimerActive: Bool { positionMarkTimer != nil }

    // MARK: - Initialization

    init(databaseManager: DatabaseManager, deferLaunchWork: Bool = false) {
        libraryManager = LibraryManager(databaseManager: databaseManager, deferLaunchWork: deferLaunchWork)
        playlistManager = PlaylistManager()
        playbackManager = PlaybackManager(libraryManager: libraryManager, playlistManager: playlistManager)

        playlistManager.setAudioPlayer(playbackManager)
        playlistManager.setLibraryManager(libraryManager)
        playbackManager.connectRemoteCommandCenter()

        playbackJournal = JSONLPlaybackJournal()
        hadFoldersAtStartup = !libraryManager.folders.isEmpty
        Self.shared = self

        observePlaybackForPersistence()
        if !deferLaunchWork {
            Task { await libraryManager.applyPeerJournal() }
        }
        startInitialRestoration()
    }

    isolated deinit {
        if let observer = libraryObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func startInitialRestoration() {
        if !hadFoldersAtStartup {
            clearAllSavedState()
            return
        }
        restoreUIStateImmediately()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.restorePlaybackState()
        }
    }

    // MARK: - Playback State Persistence

    private func observePlaybackForPersistence() {
        let playlists = playlistManager
        Publishers.MergeMany(
            playlists.$currentQueue.map { $0.map(\.id) }.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            playlists.$isShuffleEnabled.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            playlists.$repeatMode.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            playlists.$currentQueueSource.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
        .sink { [weak self] in
            MainActor.assumeIsolated { self?.saveSnapshotAfterChange() }
        }
        .store(in: &persistenceObservers)

        playbackManager.$isPlaying
            .removeDuplicates()
            .sink { [weak self] isPlaying in
                MainActor.assumeIsolated { self?.updatePositionMarkTimer(isPlaying: isPlaying) }
            }
            .store(in: &persistenceObservers)

        playbackManager.$isPlaying
            .removeDuplicates()
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.savePlaybackPosition() }
            }
            .store(in: &persistenceObservers)
    }

    private func updatePositionMarkTimer(isPlaying: Bool) {
        guard isPlaying else {
            positionMarkTimer = nil
            return
        }
        guard positionMarkTimer == nil else { return }
        positionMarkTimer = Timer.publish(every: Self.positionMarkInterval, tolerance: 2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.playbackManager.isPlaying else { return }
                    self.savePlaybackPosition()
                }
            }
    }

    private func saveSnapshotAfterChange() {
        guard let currentTrack = playbackManager.currentTrack, currentTrack.trackId != nil else { return }
        enqueueSnapshotWrite(snapshotInput(currentTrack: currentTrack), priority: .utility)
    }

    @discardableResult
    private func enqueueSnapshotWrite(_ input: SnapshotInput, priority: TaskPriority) -> Task<Void, Never> {
        let previous = snapshotWrite
        let stateKey = playbackStateKey
        let uiStateKey = playbackUIStateKey
        let task = Task {
            await previous?.value
            await Task.detached(priority: priority) {
                Self.write(Self.snapshot(from: input), stateKey: stateKey, uiStateKey: uiStateKey)
            }.value
        }
        snapshotWrite = task
        return task
    }

    func savePlaybackPosition() {
        guard let trackId = playbackManager.currentTrack?.trackId else { return }
        Self.write(PlaybackPositionMark(trackId: trackId, position: playbackManager.currentTime))
    }

    nonisolated private static func write(_ mark: PlaybackPositionMark) {
        guard let data = try? JSONEncoder().encode(mark) else { return }
        UserDefaults.standard.set(data, forKey: playbackPositionKey)
    }

    nonisolated static func savedPositionMark() -> PlaybackPositionMark? {
        UserDefaults.standard.data(forKey: playbackPositionKey)
            .flatMap { try? JSONDecoder().decode(PlaybackPositionMark.self, from: $0) }
    }

    func savePlaybackState() {
        guard let currentTrack = playbackManager.currentTrack else {
            clearAllSavedState()
            return
        }
        guard currentTrack.trackId != nil else { return }
        Self.write(Self.snapshot(from: snapshotInput(currentTrack: currentTrack)), stateKey: playbackStateKey, uiStateKey: playbackUIStateKey)
    }

    func savePlaybackStateInBackground() async {
        await playbackJournal.flush()

        guard let currentTrack = playbackManager.currentTrack else {
            clearAllSavedState()
            return
        }
        guard currentTrack.trackId != nil else { return }
        await enqueueSnapshotWrite(snapshotInput(currentTrack: currentTrack), priority: .userInitiated).value
    }

    private struct PlaybackStateSnapshot: Sendable {
        let state: PlaybackState
        let uiState: PlaybackUIState?
    }

    private struct SnapshotInput: Sendable {
        let currentTrack: Track
        let position: Double
        let queue: [Track]
        let queueIndex: Int
        let queueSource: PlaylistManager.QueueSource
        let playlistID: String?
        let volume: Float
        let shuffleEnabled: Bool
        let repeatMode: RepeatMode
    }

    private func snapshotInput(currentTrack: Track) -> SnapshotInput {
        SnapshotInput(
            currentTrack: currentTrack,
            position: playbackManager.currentTime,
            queue: playlistManager.currentQueue,
            queueIndex: playlistManager.currentQueueIndex,
            queueSource: playlistManager.currentQueueSource,
            playlistID: playlistManager.currentPlaylist?.id.uuidString,
            volume: playbackManager.volume,
            shuffleEnabled: playlistManager.isShuffleEnabled,
            repeatMode: playlistManager.repeatMode
        )
    }

    nonisolated private static func snapshot(from input: SnapshotInput) -> PlaybackStateSnapshot {
        let sourceIdentifier = input.queueSource == .playlist ? input.playlistID : nil
        let state = PlaybackState(
            currentTrack: input.currentTrack,
            playbackPosition: input.position,
            queue: input.queue,
            currentQueueIndex: input.queueIndex,
            queueSource: input.queueSource,
            sourceIdentifier: sourceIdentifier,
            volume: input.volume,
            isMuted: input.volume < 0.01,
            shuffleEnabled: input.shuffleEnabled,
            repeatMode: input.repeatMode
        )
        return PlaybackStateSnapshot(state: state, uiState: state.createUIState(from: input.currentTrack))
    }

    nonisolated private static func write(_ snapshot: PlaybackStateSnapshot, stateKey: String, uiStateKey: String) {
        if let uiState = snapshot.uiState, let uiData = try? JSONEncoder().encode(uiState) {
            UserDefaults.standard.set(uiData, forKey: uiStateKey)
        }
        do {
            let data = try JSONEncoder().encode(snapshot.state)
            UserDefaults.standard.set(data, forKey: stateKey)
            if let trackId = snapshot.state.currentTrackId {
                write(PlaybackPositionMark(trackId: trackId, position: snapshot.state.playbackPosition))
            }
            Logger.info("Playback state saved")
        } catch {
            Logger.warning("Failed to save playback state: \(error)")
        }
    }
}
