//
// NowPlayingScreen (iOS)
//
// Full-screen player: artwork-tinted surface edge to edge, grabber, cover,
// title, scrubber, transport, volume, and lyrics / AirPlay / queue controls.
// Dismissal uses the system zoom transition's interactive gesture; interactive
// sliders stay isolated through `ZoomDismissGuard`.
//

import SwiftUI
import UIKit

struct NowPlayingScreen: View {
    struct PaletteState {
        var palette = PlayerPalette.neutral
        var hasApplied = false
        var task: Task<Void, Never>?
    }

    struct TrackTransitionState {
        var displayedTrack: Track?
        var slidesForward = true
        var lastQueueIndex: Int?
    }

    @Binding var isPresented: Bool

    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject var playbackPresentation: PlaybackPresentationObservation

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true

    @Environment(\.accessibilityReduceMotion)
    var reduceMotion

    @Environment(\.dynamicTypeSize)
    var dynamicTypeSize

    @State var paletteState = PaletteState()
    @State private var fineSamplingTask: Task<Void, Never>?
    @State var activePanel: NowPlayingPanel = .artwork
    /// The cover shrinks into the panel header and grows back out of it.
    @Namespace var artworkNamespace
    /// Delayed by one step on track change so title transitions animate inside `withAnimation`.
    @State var transitionState = TrackTransitionState()
    @State var favoriteTaps = 0
    @State var dismissGuard = ZoomDismissGuard()

    init(
        isPresented: Binding<Bool>,
        playbackManager: PlaybackManager,
        playlistManager: PlaylistManager
    ) {
        _isPresented = isPresented
        self.playbackManager = playbackManager
        self.playlistManager = playlistManager
        playbackPresentation = playbackManager.presentationObservation
    }

    var track: Track? {
        playbackPresentation.currentTrack
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                PlayerBackground(palette: paletteState.palette, isPlaying: playbackPresentation.isPlaying)
                content(in: geometry.size)
            }
        }
        .zoomDismissGuard(dismissGuard)
        // Keep dark appearance on the player surface without changing underlying screens.
        .environment(\.colorScheme, .dark)
        .trackActionSheets(isActive: true, playlistManager: playlistManager)
        .toastHost()
        .onAppear {
            handleAppear()
        }
        .onDisappear {
            paletteState.task?.cancel()
            fineSamplingTask?.cancel()
            playbackManager.setFineProgressSampling(false)
        }
        .onChange(of: track?.id) { _, _ in
            advanceDisplayedTrack()
            updatePalette()
        }
        .onChange(of: track?.artworkData?.count) { _, _ in
            // Full artwork arriving for the same track skips directional slide transition.
            transitionState.displayedTrack = track
            updatePalette()
        }
        .onChange(of: useArtworkColors) { _, _ in
            updatePalette()
        }
    }

    private func handleAppear() {
        PerfSignposts.endOpenNowPlaying()
        transitionState.displayedTrack = track
        transitionState.lastQueueIndex = playlistManager.currentQueueIndex
        if let cached = PlayerPalette.cachedPalette(for: track, useArtworkColors: useArtworkColors) {
            paletteState.palette = cached
            paletteState.hasApplied = true
        } else {
            updatePalette()
        }
        // Fine scrubber sampling waits until the open zoom settles.
        fineSamplingTask?.cancel()
        fineSamplingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(TimeConstants.zoomTransitionSettle * 1000)))
            guard !Task.isCancelled else { return }
            playbackManager.setFineProgressSampling(true)
        }
    }

    private func updatePalette() {
        paletteState.task?.cancel()
        let sourceTrack = track
        let sourceTrackID = sourceTrack?.id
        let shouldUseArtwork = useArtworkColors

        paletteState.task = Task { @MainActor in
            if shouldUseArtwork, paletteState.hasApplied, let sourceTrack, sourceTrack.displayArtwork == nil {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, track?.id == sourceTrackID else { return }
            }
            let resolved = await PlayerPalette.make(for: track, useArtworkColors: shouldUseArtwork)
            guard !Task.isCancelled, track?.id == sourceTrackID, useArtworkColors == shouldUseArtwork else { return }
            withAnimation(.easeInOut(duration: paletteState.hasApplied ? 0.25 : 0.35)) {
                paletteState.palette = resolved
            }
            paletteState.hasApplied = true
        }
    }

    private func advanceDisplayedTrack() {
        let index = playlistManager.currentQueueIndex
        if let lastIndex = transitionState.lastQueueIndex {
            transitionState.slidesForward = index >= lastIndex
        }
        transitionState.lastQueueIndex = index

        let animation: Animation = reduceMotion
            ? .easeInOut(duration: AnimationDuration.mediumDuration)
            : .spring(response: 0.32, dampingFraction: 0.9)
        withAnimation(animation) {
            transitionState.displayedTrack = track
        }
    }
}
