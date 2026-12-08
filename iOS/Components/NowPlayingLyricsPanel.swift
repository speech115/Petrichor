//
// NowPlayingLyricsPanel (iOS)
//
// Track lyrics as a panel over the Now Playing artwork. Lyrics load through
// the shared LyricsStore (single-flight cache); the text scrolls, and line
// highlighting only appears when the lyrics are timed — plain lyrics are
// shown as-is, with no fake highlight. Missing lyrics are a calm empty state.
//

import PetrichorCore
import SwiftUI
import TipKit

struct NowPlayingLyricsPanel: View {
    @EnvironmentObject var libraryManager: LibraryManager
    let playbackManager: PlaybackManager
    @ObservedObject var playbackPresentation: PlaybackPresentationObservation
    let playbackProgressState: PlaybackProgressState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State var loadState: LyricsLoadState = .loading
    @AppStorage("onlineLyricsEnabled")
    private var onlineLyricsEnabled = false
    @State var currentLineIndex = -1
    /// Off while the reader scrolls the lyrics by hand, so the next line
    /// change doesn't yank the text out from under the finger.
    @State var followMode: PlayheadFollowMode = .following
    /// Where the singing is: the active line's index plus how far through it
    /// the playhead is. One value for the whole text, so crossing into the
    /// next line keeps moving forward instead of sweeping the fill back from
    /// the previous line's 1 to the new line's 0.
    @State var sungPosition: Double = -1
    private let tapTip = LyricsTapTip()

    /// How long the lyrics stay where the reader left them before following
    /// the playhead again.
    private static let resumeFollowDelay: Duration = .seconds(3)

    init(playbackManager: PlaybackManager) {
        self.playbackManager = playbackManager
        playbackPresentation = playbackManager.presentationObservation
        playbackProgressState = playbackManager.playbackProgressState
    }

    var currentTrack: Track? {
        playbackPresentation.currentTrack
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                LyricsLoadingView(reduceMotion: reduceMotion)
            case .empty(let error):
                LyricsEmptyView(
                    fetchError: error,
                    onlineLyricsEnabled: $onlineLyricsEnabled
                ) { loadLyricsForCurrentTrack(forceReload: true) }
            case let .loaded(lines, hasTimed):
                lyricsContent(lines: lines, hasTimedLyrics: hasTimed)
            }
        }
        .onAppear {
            loadLyricsForCurrentTrack()
            // Sample the playhead at 0.5s while lyrics are on screen for tight
            // line highlighting; the rate drops back to 1s when this view closes.
            playbackManager.setFineProgressSampling(true)
        }
        .onDisappear {
            followMode.cancelTask()
            playbackManager.setFineProgressSampling(false)
        }
        .onChange(of: playbackPresentation.currentTrack?.id) { _, _ in
            loadLyricsForCurrentTrack()
        }
        .onChange(of: onlineLyricsEnabled) { _, _ in
            loadLyricsForCurrentTrack(forceReload: true)
        }
        .onReceive(playbackProgressState.$currentTime) { newTime in
            updateCurrentLine(for: newTime)
        }
        // Untimed lyrics can be upgraded to timed ones in the background.
        .onReceive(LyricsStore.shared.$cached) { lyrics in
            guard let lyrics, currentTrack?.id == lyrics.trackId else { return }
            loadState = LyricsLoadState(lines: lyrics.lines, hasTimed: lyrics.hasTimed)
            updateCurrentLine(for: playbackProgressState.currentTime)
        }
    }

    // MARK: - Lyrics Content with Conditional Synced Highlight

    /// Every line keeps one weight and one layout. Swapping `.regular` for
    /// `.bold` on the active line re-measures its text, which reflows the stack
    /// under a scroll that is animating to that very line — the two fight and
    /// the highlight stutters across both the old line and the new one. Colour,
    /// opacity and scale carry the highlight instead; none of them touch layout.
    private func lyricsContent(lines: [LyricLine], hasTimedLyrics: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if hasTimedLyrics {
                        TipView(tapTip)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        lyricLine(line, index: index, hasTimedLyrics: hasTimedLyrics, proxy: proxy)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .panelEdgeFade(top: 24, bottom: 48)
            .onScrollPhaseChange { _, phase in
                handleScrollPhase(phase)
            }
            .onChange(of: currentLineIndex) { _, _ in
                scrollToCurrentLine(proxy)
            }
            .onChange(of: followMode.isFollowing) { _, follows in
                if follows { scrollToCurrentLine(proxy) }
            }
            .onDisappear { followMode.cancelTask() }
        }
    }

    @ViewBuilder
    private func lyricLine(_ line: LyricLine, index: Int, hasTimedLyrics: Bool, proxy: ScrollViewProxy) -> some View {
        let isActive = hasTimedLyrics && currentLineIndex == index
        let text = Text(line.text.isEmpty ? " " : line.text)
            // Content text in a scrolling panel: a real text
            // style, free to grow with Dynamic Type.
            .font(.title.weight(.bold))
            .textRenderer(LyricLineFill(progress: min(1, max(0, sungPosition - Double(index))), isLit: isActive))
            .opacity(!hasTimedLyrics || isActive ? 1 : 0.35)
            // Apple Music softens the lines around the sung one while the
            // text follows the song, and sharpens all of them for reading
            // once the reader scrolls by hand.
            .blur(radius: hasTimedLyrics && !isActive && followMode.isFollowing && !reduceMotion ? 1.5 : 0)
            .scaleEffect(isActive ? 1.02 : 1.0, anchor: .leading)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lineSpacing(2)
            .animation(highlightAnimation, value: isActive)
            .id(index)

        if hasTimedLyrics {
            // A tap on a line plays from it, as in Apple Music, and hands the
            // scroll back to the playhead at once.
            Button {
                tapTip.invalidate(reason: .actionPerformed)
                playbackManager.seekTo(time: line.startTime)
                followMode.cancelTask()
                followMode = .following
                scrollToCurrentLine(proxy)
            } label: {
                text
            }
            .buttonStyle(.plain)
        } else {
            text
        }
    }

    private func scrollToCurrentLine(_ proxy: ScrollViewProxy) {
        guard followMode.isFollowing, loadState.hasTimedLyrics, currentLineIndex >= 0 else { return }
        withAnimation(scrollAnimation) {
            proxy.scrollTo(currentLineIndex, anchor: UnitPoint(x: 0.5, y: 0.3))
        }
    }

    /// A touch takes the scroll over at once, mid auto-scroll included; the
    /// playhead gets it back after the reader has let go for a moment.
    private func handleScrollPhase(_ phase: ScrollPhase) {
        switch phase {
        case .interacting:
            followMode.cancelTask()
            followMode = .pausedByReader(nil)
        case .idle where !followMode.isFollowing:
            followMode.cancelTask()
            let task = Task { @MainActor in
                try? await Task.sleep(for: Self.resumeFollowDelay)
                guard !Task.isCancelled else { return }
                followMode = .following
            }
            followMode = .pausedByReader(task)
        default:
            break
        }
    }

    private var highlightAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.22)
    }

    private var scrollAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.32)
    }
}
