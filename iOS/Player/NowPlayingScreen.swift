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
    private struct PaletteState {
        var palette = PlayerPalette.neutral
        var hasApplied = false
        var task: Task<Void, Never>?
    }

    private struct TrackTransitionState {
        var displayedTrack: Track?
        var slidesForward = true
        var lastQueueIndex: Int?
    }

    @Binding var isPresented: Bool

    let playbackManager: PlaybackManager
    let playlistManager: PlaylistManager
    @ObservedObject private var playbackPresentation: PlaybackPresentationObservation

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    @State private var paletteState = PaletteState()
    @State private var fineSamplingTask: Task<Void, Never>?
    @State private var activePanel: NowPlayingPanel = .artwork
    /// The cover shrinks into the panel header and grows back out of it.
    @Namespace private var artworkNamespace
    /// Delayed by one step on track change so title transitions animate inside `withAnimation`.
    @State private var transitionState = TrackTransitionState()
    @State private var favoriteTaps = 0
    @State private var dismissGuard = ZoomDismissGuard()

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

    private var track: Track? {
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

    // MARK: - Content

    private func content(in size: CGSize) -> some View {
        let artworkRatio: CGFloat = dynamicTypeSize.isAccessibilitySize ? 0.30 : 0.44
        let artworkSide = max(0, min(size.width - 56, size.height * artworkRatio))
        let controlSpacing: CGFloat = dynamicTypeSize.isAccessibilitySize ? 14 : 22

        return VStack(spacing: 0) {
            grabber
            upperContent(artworkSide: artworkSide, controlSpacing: controlSpacing)
            lowerControls(spacing: controlSpacing)
        }
        .padding(.top, 8)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func upperContent(artworkSide: CGFloat, controlSpacing: CGFloat) -> some View {
        if activePanel == .artwork {
            Spacer(minLength: 12)
            swipeableCover
                .animation(coverScaleAnimation) {
                    $0.scaleEffect(playbackPresentation.isPlaying ? 1 : 0.78)
                }
                .matchedGeometryEffect(id: "artwork", in: artworkNamespace)
                .frame(width: artworkSide, height: artworkSide)
            Spacer(minLength: 12)
            titleRowView
                .matchedGeometryEffect(id: "title", in: artworkNamespace, properties: .position, anchor: .trailing)
                .padding(.horizontal, 28)
                .padding(.bottom, controlSpacing)
        } else {
            HStack(spacing: 14) {
                Button(action: dismissPanel) {
                    artwork
                        .matchedGeometryEffect(id: "artwork", in: artworkNamespace)
                        .frame(width: 64, height: 64)
                }
                .buttonStyle(TransportButtonStyle())
                .accessibilityLabel(String(localized: "Close"))
                titleRowView
                    .matchedGeometryEffect(id: "title", in: artworkNamespace, properties: .position, anchor: .trailing)
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 12)

            panelContent(for: activePanel)
                .frame(maxHeight: .infinity)
                .transition(panelTransition)
        }
    }

    private func lowerControls(spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            PlayerScrubber(palette: paletteState.palette, playbackManager: playbackManager)
                .blocksZoomDismiss(dismissGuard, id: "scrubber")
            PlayerTransport(palette: paletteState.palette, playbackManager: playbackManager, playlistManager: playlistManager)
            NowPlayingVolumeRow(palette: paletteState.palette, dismissGuard: dismissGuard)
            NowPlayingAccessoryRow(
                activePanel: activePanel,
                hasTrack: track != nil,
                palette: paletteState.palette,
                onTogglePanel: togglePanel
            )
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
    }

    private var titleRowView: some View {
        NowPlayingTitleRow(
            displayedTrack: transitionState.displayedTrack,
            currentTrack: track,
            palette: paletteState.palette,
            isCompact: activePanel != .artwork,
            titleTransition: titleTransition,
            playlistManager: playlistManager,
            favoriteTaps: $favoriteTaps,
            onNavigate: navigate
        )
    }

    private var grabber: some View {
        Button {
            isPresented = false
        } label: {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 36, height: 5)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Close"))
    }

    // MARK: - Artwork & Transitions

    private var coverScaleAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: AnimationDuration.mediumDuration)
            : .spring(response: 0.5, dampingFraction: 0.68)
    }

    private var titleTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let entering: CGFloat = transitionState.slidesForward ? 20 : -20
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: entering)),
            removal: .opacity.combined(with: .offset(x: -entering))
        )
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

    private var swipeableCover: some View {
        artwork
            .contentShape(Rectangle())
            .gesture(coverSwipe)
    }

    private var coverSwipe: HorizontalPanGesture {
        HorizontalPanGesture { _ in
        } onEnded: { dx, velocity in
            let swiped = abs(dx) > 40 || (abs(dx) > 12 && abs(velocity) > 400)
            guard swiped else { return }
            guard let neighbor = playlistManager.adjacentQueueTrack(forward: dx < 0) else { return }
            playlistManager.playFromQueue(at: neighbor.index)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private var artwork: some View {
        CrossfadeArtwork(
            artwork: playbackPresentation.artwork,
            cornerRadius: 12,
            iconSize: 72,
            maxPixelSize: 960,
            fallbackMaxPixelSize: 180
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
    }

    // MARK: - Panels

    @ViewBuilder
    private func panelContent(for panel: NowPlayingPanel) -> some View {
        switch panel {
        case .queue:
            NowPlayingQueuePanel(
                palette: paletteState.palette,
                playbackManager: playbackManager,
                playlistManager: playlistManager
            )
        case .lyrics:
            NowPlayingLyricsPanel(playbackManager: playbackManager)
        case .artwork:
            EmptyView()
        }
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.3)
    }

    private var panelTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 16))
                .animation(.smooth(duration: 0.35).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.15))
        )
    }

    private func togglePanel(_ panel: NowPlayingPanel) {
        withAnimation(panelAnimation) {
            activePanel = activePanel == panel ? .artwork : panel
        }
    }

    private func dismissPanel() {
        withAnimation(panelAnimation) {
            activePanel = .artwork
        }
    }

    private func navigate(to filter: LibraryFilterType, value: String) {
        NotificationCenter.default.post(
            name: .goToLibraryFilter,
            object: nil,
            userInfo: ["filterType": filter, "filterValue": value]
        )
    }
}
