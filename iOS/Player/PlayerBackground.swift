//
// PlayerBackground (iOS)
//
// The Now Playing ambient surface: a single GPU-accelerated 3x3 `MeshGradient`
// fed from the cover's exposure-normalized color mesh (`PlayerBackdrop`).
// Interior control points drift slowly while playback is active and freeze
// when paused or under Reduce Motion. On a track change the 9 colors morph
// smoothly in place on the GPU without fading through a neutral fill or
// stacking rotating full-screen bitmaps.
//

import SwiftUI

struct PlayerBackground: View {
    let palette: PlayerPalette
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.scenePhase)
    private var scenePhase

    var body: some View {
        TimelineView(.animation(
            minimumInterval: 1 / 15,
            paused: reduceMotion || !isPlaying || scenePhase != .active
        )) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: controlPoints(at: time),
                    colors: palette.meshColors,
                    smoothsColors: true
                )
                .animation(.easeInOut(duration: 0.9), value: palette.backdropMesh)

                LinearGradient(
                    colors: [.black.opacity(0.02), .black.opacity(0.10), .black.opacity(0.32)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
    }

    /// Subtle, organic drift of the non-corner mesh vertices. Keeping the four
    /// corners pinned prevents edge gaps at any aspect ratio.
    private func controlPoints(at time: TimeInterval) -> [SIMD2<Float>] {
        guard !reduceMotion else {
            return Self.staticPoints
        }

        let topMidX = Float(0.5 + 0.14 * sin(time * 2 * .pi / 31))
        let leftMidY = Float(0.5 + 0.14 * cos(time * 2 * .pi / 27))
        let centerX = Float(0.5 + 0.18 * sin(time * 2 * .pi / 23 + 0.7))
        let centerY = Float(0.5 + 0.18 * cos(time * 2 * .pi / 37 + 1.4))
        let rightMidY = Float(0.5 + 0.14 * sin(time * 2 * .pi / 29 + 2.1))
        let bottomMidX = Float(0.5 + 0.14 * cos(time * 2 * .pi / 35 + 1.1))

        return [
            SIMD2(0, 0), SIMD2(topMidX, 0), SIMD2(1, 0),
            SIMD2(0, leftMidY), SIMD2(centerX, centerY), SIMD2(1, rightMidY),
            SIMD2(0, 1), SIMD2(bottomMidX, 1), SIMD2(1, 1)
        ]
    }

    private static let staticPoints: [SIMD2<Float>] = [
        SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
        SIMD2(0, 0.5), SIMD2(0.5, 0.5), SIMD2(1, 0.5),
        SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1)
    ]
}
