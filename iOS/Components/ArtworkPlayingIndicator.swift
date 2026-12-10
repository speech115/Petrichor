//
// ArtworkPlayingIndicator (iOS)
//
// Music's playing mark over a row's cover: five white dots across the middle
// of the artwork. Paused, they sit still as dots; playing, they stretch into
// bars that rise and fall. Reduce Motion keeps them as dots.
//
// The phase is a function of wall-clock time, so a row scrolled back into
// view joins the motion where it is instead of restarting it.
//

import SwiftUI

struct ArtworkPlayingIndicator: View {
    let track: Track
    let nowPlaying: PlaybackRowObservation

    init(track: Track, playbackManager: PlaybackManager) {
        self.track = track
        nowPlaying = playbackManager.rowObservation
    }

    var body: some View {
        if nowPlaying.isCurrent(track) {
            // A light dim, so white dots read on a pale cover too.
            ZStack {
                Color.black.opacity(0.25)
                PlayingDots(animating: nowPlaying.isPlaying)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }
}

private struct PlayingDots: View {
    var animating: Bool

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.playerSurfaceCoversContent)
    private var playerSurfaceCoversContent
    @Environment(\.scenePhase)
    private var scenePhase

    private static let dot: CGFloat = 4
    private static let tallest: CGFloat = 16
    private static let spacing: CGFloat = 2.5
    private static let barCount = 5
    private static let totalWidth: CGFloat = CGFloat(barCount) * dot + CGFloat(barCount - 1) * spacing
    private static let speeds: [Double] = [6.1, 4.7, 7.3, 5.2, 6.7]
    private static let phases: [Double] = [0, 2.1, 4.3, 1.2, 3.4]

    private var moving: Bool {
        animating && !reduceMotion && !playerSurfaceCoversContent && scenePhase == .active
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !moving)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let active = moving
            Canvas { graphics, size in
                let midY = size.height / 2
                let radius = Self.dot / 2
                for index in 0..<Self.barCount {
                    let barHeight = active ? height(index, time) : Self.dot
                    let originX = CGFloat(index) * (Self.dot + Self.spacing)
                    let rect = CGRect(x: originX, y: midY - barHeight / 2, width: Self.dot, height: barHeight)
                    graphics.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(.white))
                }
            }
            .frame(width: Self.totalWidth, height: Self.tallest)
        }
        .shadow(color: .black.opacity(0.35), radius: 2)
        .accessibilityHidden(true)
    }

    private func height(_ index: Int, _ time: TimeInterval) -> CGFloat {
        let wave = (sin(time * Self.speeds[index] + Self.phases[index]) + 1) / 2
        return Self.dot + (Self.tallest - Self.dot) * wave
    }
}

extension PlaybackManager {
    /// Whether `track` is the one loaded in the player, matched by database
    /// id and, for tracks without one, by file path.
    func isCurrent(_ track: Track) -> Bool {
        guard let current = currentTrack else { return false }
        if let currentID = current.trackId, let trackID = track.trackId {
            return currentID == trackID
        }
        return current.url.path == track.url.path
    }
}
