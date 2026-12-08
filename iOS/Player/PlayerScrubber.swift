//
// PlayerScrubber (iOS)
//
// The Now Playing seek bar. A flat capsule with no visible handle: it grows
// under the finger while scrubbing and settles back when released, the way
// Apple Music's does. Times sit under the ends — elapsed on the left,
// remaining on the right.
//
// The seek math is the shared SeekScrub module; only the presentation is
// local to iOS.
//

import PetrichorCore
import SwiftUI

struct PlayerScrubber: View {
    let palette: PlayerPalette
    let playbackManager: PlaybackManager
    @ObservedObject private var playbackPresentation: PlaybackPresentationObservation
    @ObservedObject private var playbackProgressState: PlaybackProgressState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    private enum ScrubPhase {
        case idle
        case dragging(anchor: DragAnchor, time: Double)
        case settling(time: Double, releaseTask: Task<Void, Never>)

        var isScrubbing: Bool {
            if case .idle = self { return false }
            return true
        }

        var time: Double? {
            switch self {
            case .idle: return nil
            case .dragging(_, let time), .settling(let time, _): return time
            }
        }

        var releaseTask: Task<Void, Never>? {
            if case .settling(_, let task) = self { return task }
            return nil
        }
    }

    @State private var scrubPhase: ScrubPhase = .idle
    /// Resets on its own when the system cancels the drag, which skips
    /// `onEnded`; `endCancelledDrag` clears the scrub then.
    @GestureState private var isDragging = false
    /// The fill's drawn fraction. Follows `fraction`, tweening only ordinary
    /// playback samples (see `followFraction`).
    @State private var shownFraction: Double = 0

    /// Where a drag started, and on which queue entry. The track keeps playing
    /// under the finger, so it can end mid-drag; the release must not seek the
    /// next play to a position computed for this one. Keyed by entry, not by
    /// song: Repeat One and a duplicate queue row replay the same song.
    private struct DragAnchor {
        let entryID: AudioEntryId?
        let startTime: Double
    }

    init(palette: PlayerPalette, playbackManager: PlaybackManager) {
        self.palette = palette
        self.playbackManager = playbackManager
        playbackPresentation = playbackManager.presentationObservation
        playbackProgressState = playbackManager.playbackProgressState
    }

    private var duration: Double {
        playbackPresentation.currentTrack?.duration ?? 0
    }

    private var isScrubbing: Bool {
        scrubPhase.isScrubbing
    }

    private var elapsed: Double {
        scrubPhase.time ?? playbackProgressState.currentTime
    }

    /// The scrubber reads to VoiceOver as one element: "Playback position,
    /// 1:23 of 3:45, adjustable". Swiping up or down seeks by a fixed step;
    /// the visible bar and the times are presentation for the same value.
    private static let accessibilitySeekStep: Double = 15

    /// How long the bar stays in "scrubbing" after release so the playhead can
    /// catch up with the seek instead of snapping back for one frame.
    private static let releaseDelay: TimeInterval = 0.12

    var body: some View {
        VStack(spacing: 6) {
            track

            HStack {
                Text(HelperUtils.formattedDuration(elapsed))
                Spacer(minLength: 8)
                if playbackPresentation.currentTrack?.isLossless == true, !dynamicTypeSize.isAccessibilitySize {
                    Label(String(localized: "Lossless"), systemImage: "waveform")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                }
                Text("-" + HelperUtils.formattedDuration(max(0, duration - elapsed)))
            }
            // A real text style, not a scaled raw size: the audit's Dynamic
            // Type check only recognises fonts linked to a text style, and
            // caption (12 pt) matches the fixed size it replaces. The row
            // grows with the type size; the player layout absorbs it.
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundColor(palette.secondary)
        }
        .disabled(playbackPresentation.currentTrack == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Playback position"))
        .accessibilityValue(accessibilityValue)
        // `.accessibilityAdjustableAction` itself adds the adjustable trait.
        .accessibilityAdjustableAction { direction in
            let step = Self.accessibilitySeekStep
            let target: Double
            switch direction {
            case .increment:
                target = min(duration, elapsed + step)
            case .decrement:
                target = max(0, elapsed - step)
            @unknown default:
                return
            }
            playbackManager.seekTo(time: target)
        }
        .onDisappear {
            scrubPhase.releaseTask?.cancel()
        }
    }

    private var accessibilityValue: String {
        String(
            localized: "\(HelperUtils.formattedDuration(elapsed)) of \(HelperUtils.formattedDuration(duration))"
        )
    }

    private var track: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                // A plain rectangle clipped by the track's capsule, the way
                // the system's linear ProgressView draws its fill: near 0:00
                // the sliver follows the track's rounded end instead of being
                // a capsule of its own, which at a few points wide was a hard
                // square stub at the start of a round bar.
                Rectangle()
                    .fill(palette.control)
                    .frame(width: geometry.size.width * shownFraction)
            }
            .frame(height: 12)
            .clipShape(Capsule())
            .scaleEffect(y: isScrubbing ? 1 : 7 / 12)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: geometry.size.width))
            .onChange(of: isDragging) { _, dragging in
                if !dragging { endCancelledDrag() }
            }
            .animation(
                reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88),
                value: isScrubbing
            )
        }
        .frame(height: 20)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: isScrubbing) { _, scrubbing in scrubbing }
        .onAppear { shownFraction = fraction }
        .onChange(of: fraction) { old, new in followFraction(from: old, to: new) }
    }

    /// The playhead arrives once per sample, not once per frame, so the fill
    /// would step half a second at a time. Tweening linearly across exactly one
    /// sampling interval lands each new value just as the next one arrives,
    /// which is what makes the bar move continuously. Everything else lands at
    /// once: under the finger while scrubbing, and on a skip or a seek — a
    /// one-second slide back to 0:00 there kept the bar a beat behind the tap.
    private func followFraction(from old: Double, to new: Double) {
        let interval = playbackProgressState.sampleInterval
        guard !isScrubbing,
              SeekScrub.isPlaybackTick(from: old * duration, to: new * duration, sampleInterval: interval) else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shownFraction = new }
            return
        }
        withAnimation(.linear(duration: interval)) { shownFraction = new }
    }

    private var fraction: Double {
        SeekScrub.fillFraction(
            currentTime: playbackProgressState.currentTime,
            duration: duration,
            scrubbing: isScrubbing,
            scrubTime: scrubPhase.time ?? playbackProgressState.currentTime
        )
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        // The standard movement threshold ignores taps and stationary touches.
        DragGesture()
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in handleScrubChanged(value, width: width) }
            .onEnded { value in handleScrubEnded(value, width: width) }
    }

    private func handleScrubChanged(_ value: DragGesture.Value, width: CGFloat) {
        scrubPhase.releaseTask?.cancel()
        let entryID = playbackManager.currentEntryId
        let anchor: DragAnchor
        switch scrubPhase {
        case .dragging(let existing, _):
            anchor = existing
        case .idle, .settling:
            anchor = DragAnchor(entryID: entryID, startTime: elapsed)
        }
        guard anchor.entryID == entryID else {
            scrubPhase = .idle
            return
        }
        let time = SeekScrub.dragTime(
            startTime: anchor.startTime,
            translation: Double(value.translation.width),
            width: Double(width),
            duration: duration
        )
        // Only the bar follows the finger; the audio seeks once on release.
        scrubPhase = .dragging(anchor: anchor, time: time)
    }

    private func handleScrubEnded(_ value: DragGesture.Value, width: CGFloat) {
        guard case .dragging(let anchor, _) = scrubPhase else { return }
        guard anchor.entryID == playbackManager.currentEntryId else {
            scrubPhase = .idle
            return
        }
        let time = SeekScrub.dragTime(
            startTime: anchor.startTime,
            translation: Double(value.translation.width),
            width: Double(width),
            duration: duration
        )
        playbackManager.seekTo(time: time)
        // Give the playhead a beat to catch up before leaving scrubbing state.
        let task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(Self.releaseDelay * 1000)))
            guard !Task.isCancelled else { return }
            scrubPhase = .idle
        }
        scrubPhase = .settling(time: time, releaseTask: task)
    }

    /// A drag that ended normally has already cleared its anchor in `onEnded`.
    /// One still anchored was cancelled: the bar returns to the playhead and
    /// the audio stays where it is.
    private func endCancelledDrag() {
        guard case .dragging = scrubPhase else { return }
        scrubPhase = .idle
    }
}
