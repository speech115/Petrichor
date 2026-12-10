import SwiftUI

/// Immersive mode's phase. Shown and closing carry the toolbar's visibility from
/// before immersive hid it, so closing restores it, and a reopen while the
/// restore is pending keeps it, not the hidden state.
private enum MainWindowImmersivePhase {
    case closed
    case shown(toolbarWasVisible: Bool)
    case closing(toolbarWasVisible: Bool)
}

/// Immersive mode, covering the main window from the bottom edge.
struct MainWindowImmersive: ViewModifier {
    /// Plain reference: while immersive mode is closed this modifier subscribes
    /// to zero playback publications.
    let playbackManager: PlaybackManager

    @AppStorage("useArtworkColors")
    private var useArtworkColors = true
    @AppStorage("tintNowPlayingBackground")
    private var tintNowPlayingBackground = true
    @Environment(\.colorScheme)
    private var colorScheme

    @State private var phase = MainWindowImmersivePhase.closed

    private var isShown: Bool {
        if case .shown = phase { true } else { false }
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isShown {
                    immersiveView
                        .transition(.move(edge: .bottom))
                }
            }
            .onChange(of: isShown) { _, shown in
                guard !shown else { return }

                DispatchQueue.main.asyncAfter(deadline: .now() + AnimationDuration.immersiveTransition) {
                    guard case .closing(let wasVisible) = phase else { return }
                    WindowManager.shared.mainWindow?.toolbar?.isVisible = wasVisible
                    phase = .closed
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleImmersivePlayer)) { _ in
                if isShown {
                    withAnimation(.easeInOut(duration: AnimationDuration.immersiveTransition)) {
                        close()
                    }
                } else if playbackManager.currentTrack != nil {
                    open()
                }
            }
    }

    private var immersiveView: some View {
        ImmersiveView(
            isPresented: Binding(get: { isShown }, set: { if !$0 { close() } }),
            artwork: NowPlayingArtwork.image(for: playbackManager.nowPlayingArtwork.shown),
            gradient: NowPlayingArtwork.gradient(
                for: playbackManager.currentTrack,
                isDark: colorScheme == .dark,
                enabled: useArtworkColors && tintNowPlayingBackground
            ),
            trackID: playbackManager.nowPlayingArtwork.shown?.trackID,
            isDarkMode: colorScheme == .dark
        )
    }

    /// Opens immersive mode, hiding the toolbar only once the cover animation finishes
    /// so its reflow stays hidden behind immersive (hiding earlier reveals a jump).
    private func open() {
        let toolbarWasVisible = switch phase {
        case .closed:
            WindowManager.shared.mainWindow?.toolbar?.isVisible ?? true
        case .shown(let wasVisible), .closing(let wasVisible):
            wasVisible
        }
        withAnimation(.easeInOut(duration: AnimationDuration.immersiveTransition)) {
            phase = .shown(toolbarWasVisible: toolbarWasVisible)
        }
        // Hide the toolbar after the cover animation via a timed dispatch rather than
        // withAnimation's completion handler, which fires unreliably on macOS 14.
        DispatchQueue.main.asyncAfter(deadline: .now() + AnimationDuration.immersiveTransition) {
            if isShown {
                WindowManager.shared.mainWindow?.toolbar?.isVisible = false
            }
        }
    }

    private func close() {
        guard case .shown(let wasVisible) = phase else { return }
        phase = .closing(toolbarWasVisible: wasVisible)
    }
}
