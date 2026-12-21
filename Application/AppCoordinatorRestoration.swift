//
//  AppCoordinatorRestoration.swift
//  Petrichor
//
//  Playback queue and playhead restoration helpers for AppCoordinator.
//

import Foundation
import GRDB

extension AppCoordinator {
    func clearAllSavedState() {
        UserDefaults.standard.removeObject(forKey: playbackStateKey)
        UserDefaults.standard.removeObject(forKey: playbackUIStateKey)
        UserDefaults.standard.removeObject(forKey: Self.playbackPositionKey)
        playbackManager.dropRestoredTile()
    }

    func restoreUIStateImmediately() {
        guard let uiData = UserDefaults.standard.data(forKey: playbackUIStateKey),
              let uiState = try? JSONDecoder().decode(PlaybackUIState.self, from: uiData) else {
            return
        }
        playbackManager.restoreUIState(uiState)
    }

    func restorePlaybackState() {
        guard !isRestoringPlayback else { return }
        isRestoringPlayback = true

        if libraryManager.totalTrackCount == 0 {
            if libraryManager.folders.isEmpty {
                clearAllSavedState()
                isRestoringPlayback = false
                return
            }
            libraryObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name("LibraryDidLoad"),
                object: libraryManager,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.libraryDidLoad()
                }
            }
            return
        }

        performActualRestoration()
    }

    private func libraryDidLoad() {
        if let observer = libraryObserver {
            NotificationCenter.default.removeObserver(observer)
            libraryObserver = nil
        }
        if !hadFoldersAtStartup {
            playbackManager.abandonPendingPlayOnRestore()
            isRestoringPlayback = false
            return
        }
        if libraryManager.folders.isEmpty || libraryManager.totalTrackCount == 0 {
            clearAllSavedState()
            isRestoringPlayback = false
            return
        }
        performActualRestoration()
    }

    private func performActualRestoration() {
        guard let data = UserDefaults.standard.data(forKey: playbackStateKey) else {
            playbackManager.dropRestoredTile()
            isRestoringPlayback = false
            return
        }
        let database = libraryManager.databaseManager
        let libraryManager = self.libraryManager
        Task {
            defer { isRestoringPlayback = false }
            await libraryManager.folderAccessResolutionTask?.value
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.loadRestoration(from: data, database: database)
            }.value
            switch outcome {
            case .discard:
                clearAllSavedState()
            case .restore(let restoration):
                apply(restoration)
            }
        }
    }

    private struct Restoration: Sendable {
        let state: PlaybackState
        let queue: [Track]
        let currentTrack: Track?
        let queueIndex: Int
        let position: Double
        let isCurrentTrackReadable: Bool
    }

    private enum RestorationOutcome: Sendable {
        case discard
        case restore(Restoration)
    }

    nonisolated private static func loadRestoration(from data: Data, database: DatabaseManager) -> RestorationOutcome {
        let state: PlaybackState
        do {
            state = try JSONDecoder().decode(PlaybackState.self, from: data)
        } catch {
            Logger.warning("Failed to restore playback state: \(error)")
            return .discard
        }
        guard Date().timeIntervalSince(state.savedDate) <= 7 * 24 * 60 * 60 else { return .discard }

        let savedQueueCount = !state.queueTrackIds.isEmpty ? state.queueTrackIds.count : state.queueTrackPaths.count
        guard savedQueueCount > 0 else { return .discard }

        let restoredQueue = resolveRestoredQueue(from: state, database: database)
        let restorationRatio = Double(restoredQueue.count) / Double(savedQueueCount)
        guard restorationRatio >= 0.5, !restoredQueue.isEmpty else { return .discard }

        let (currentTrackId, queueIndex, position) = resolvePlayhead(state: state, restoredQueue: restoredQueue)
        let currentTrack = currentTrackId.flatMap { id in restoredQueue.first { $0.trackId == id } }
            ?? state.currentTrackPath.flatMap { path in
                restoredQueue.first { LibraryPathStore.storedPath(for: $0.url) == path }
            }
        let isReadable = currentTrack.map {
            FileManager.default.fileExists(atPath: $0.url.path)
                && FileManager.default.isReadableFile(atPath: $0.url.path)
        } ?? false

        return .restore(Restoration(
            state: state,
            queue: restoredQueue,
            currentTrack: currentTrack,
            queueIndex: queueIndex,
            position: position,
            isCurrentTrackReadable: isReadable
        ))
    }

    nonisolated private static func resolveRestoredQueue(
        from state: PlaybackState,
        database: DatabaseManager
    ) -> [Track] {
        let trackIdsNeeded = Set(state.queueTrackIds + [state.currentTrackId].compactMap { $0 })
        var relevantTracks = trackIdsNeeded.isEmpty ? [] : database.getTracks(byIds: Array(trackIdsNeeded))
        if relevantTracks.isEmpty, !state.queueTrackPaths.isEmpty {
            relevantTracks = (try? database.dbQueue.read { db in
                try Track.filter(state.queueTrackPaths.contains(Track.Columns.path)).fetchAll(db)
            }) ?? []
        }

        let trackIdMap = Dictionary(
            relevantTracks.compactMap { track in track.trackId.map { ($0, track) } }
        ) { first, _ in first }
        let trackPathMap = Dictionary(
            relevantTracks.map { (LibraryPathStore.storedPath(for: $0.url), $0) }
        ) { first, _ in first }

        if state.queueTrackIds.isEmpty {
            return state.queueTrackPaths.compactMap { trackPathMap[$0] }
        }
        return state.queueTrackIds.enumerated().compactMap { index, trackId in
            if let track = trackIdMap[trackId] {
                return track
            }
            guard index < state.queueTrackPaths.count else { return nil }
            return trackPathMap[state.queueTrackPaths[index]]
        }
    }

    nonisolated private static func resolvePlayhead(
        state: PlaybackState,
        restoredQueue: [Track]
    ) -> (trackId: Int64?, queueIndex: Int, position: Double) {
        if let mark = savedPositionMark(),
           let markIndex = restoredQueue.firstIndex(where: { $0.trackId == mark.trackId }) {
            return (mark.trackId, markIndex, mark.position)
        }
        return (state.currentTrackId, state.currentQueueIndex, state.playbackPosition)
    }

    private func apply(_ restoration: Restoration) {
        guard !playbackManager.hasEngineSession else {
            Logger.info("Playback started before restoration finished; keeping it")
            return
        }
        let state = restoration.state
        playlistManager.isShuffleEnabled = state.shuffleEnabled
        playlistManager.repeatMode = state.repeatModeEnum
        playbackManager.setVolume(state.isMuted ? 0 : state.volume)
        playlistManager.replaceCurrentQueue(
            restoration.queue,
            index: min(restoration.queueIndex, restoration.queue.count - 1)
        )
        playlistManager.currentQueueSource = state.queueSourceEnum

        if case .playlist = state.queueSourceEnum,
           let uuid = state.sourceIdentifier.flatMap(UUID.init),
           let playlist = playlistManager.playlists.first(where: { $0.id == uuid }) {
            playlistManager.currentPlaylist = playlist
        }

        if let currentTrack = restoration.currentTrack {
            guard restoration.isCurrentTrackReadable else {
                clearAllSavedState()
                return
            }
            playbackManager.prepareTrackForRestoration(currentTrack, at: restoration.position)
            Logger.info("Playback state restored")
        } else {
            playbackManager.dropRestoredTile()
        }
    }

    func handleLibraryChanged() {
        guard let savedStateData = UserDefaults.standard.data(forKey: playbackStateKey),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: savedStateData) else {
            return
        }
        if let trackId = state.currentTrackId,
           !libraryManager.databaseManager.trackExists(withId: trackId) {
            UserDefaults.standard.removeObject(forKey: playbackStateKey)
        }
        if let uiData = UserDefaults.standard.data(forKey: playbackUIStateKey),
           (try? JSONDecoder().decode(PlaybackUIState.self, from: uiData)) != nil,
           UserDefaults.standard.data(forKey: playbackStateKey) == nil {
            UserDefaults.standard.removeObject(forKey: playbackUIStateKey)
        }
    }
}
