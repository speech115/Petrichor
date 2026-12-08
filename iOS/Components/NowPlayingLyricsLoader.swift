//
// NowPlayingLyricsLoader (iOS)
//
// State types, async loading, and playhead-line synchronization extracted from
// NowPlayingLyricsPanel.
//

import PetrichorCore
import SwiftUI

enum LyricsLoadState {
    case loading
    case loaded(lines: [LyricLine], hasTimed: Bool)
    case empty(error: NSError?)

    init(lines: [LyricLine], hasTimed: Bool) {
        if lines.isEmpty {
            self = .empty(error: nil)
        } else {
            self = .loaded(lines: lines, hasTimed: hasTimed)
        }
    }

    var lines: [LyricLine] {
        if case .loaded(let lines, _) = self { return lines }
        return []
    }

    var hasTimedLyrics: Bool {
        if case .loaded(_, let hasTimed) = self { return hasTimed }
        return false
    }
}

enum PlayheadFollowMode {
    case following
    case pausedByReader(Task<Void, Never>?)

    var isFollowing: Bool {
        if case .following = self { return true }
        return false
    }

    func cancelTask() {
        if case .pausedByReader(let task) = self {
            task?.cancel()
        }
    }
}

extension NowPlayingLyricsPanel {
    // MARK: - Loading & Sync

    func loadLyricsForCurrentTrack(forceReload: Bool = false) {
        guard let track = currentTrack else {
            loadState = .empty(error: nil)
            return
        }

        currentLineIndex = -1
        sungPosition = -1
        followMode.cancelTask()
        followMode = .following
        let loadedTrackId = track.id

        if !forceReload, let cached = libraryManager.cachedLyrics(for: loadedTrackId) {
            loadState = LyricsLoadState(lines: cached.lines, hasTimed: cached.hasTimed)
            updateCurrentLine(for: playbackProgressState.currentTime)
            return
        }

        loadState = .loading
        Task {
            await fetchLyrics(for: track, loadedTrackId: loadedTrackId, forceReload: forceReload)
        }
    }

    private func fetchLyrics(for track: Track, loadedTrackId: Track.ID, forceReload: Bool) async {
        do {
            // Shared cache + single-flight: concurrent lyrics views (main window,
            // mini player, immersive) for the same track load only once.
            let result = try await libraryManager.lyrics(
                for: track,
                forceReload: forceReload
            )
            await MainActor.run {
                guard currentTrack?.id == loadedTrackId else { return }
                loadState = LyricsLoadState(lines: result.lines, hasTimed: result.hasTimed)
            }
        } catch is CancellationError {
            return
        } catch {
            await MainActor.run {
                guard currentTrack?.id == loadedTrackId else { return }
                loadState = .empty(error: error as NSError)
            }
        }
    }

    /// Determine the current lyric line based on playback time.
    /// Only executed for timed lyrics; for untimed lyrics this does nothing.
    func updateCurrentLine(for time: TimeInterval) {
        let lines = loadState.lines
        guard loadState.hasTimedLyrics, !lines.isEmpty else { return }

        let newIndex = LyricsTimeline.activeLineIndex(in: lines, at: time)

        // Written plainly: the highlight and the scroll each declare their own
        // animation. Wrapping the index change here layered a third transaction
        // over both and drove them at different speeds.
        if newIndex != currentLineIndex {
            currentLineIndex = newIndex
        }

        // The playhead arrives once per sample. The fill heads for where the
        // song will be by the next one, so it sweeps on time; paused, it stops.
        let interval = playbackProgressState.sampleInterval
        let isPlaying = playbackPresentation.isPlaying
        let queryTime = isPlaying ? time + interval : time
        let position = newIndex < 0
            ? -1
            : Double(newIndex) + LyricsTimeline.lineProgress(in: lines, index: newIndex, at: queryTime)
        let isSweep = isPlaying && position >= sungPosition && position - sungPosition < 2
        withAnimation(isSweep ? .linear(duration: interval) : nil) {
            sungPosition = position
        }
    }
}
