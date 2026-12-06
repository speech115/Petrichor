//
// PlayerPalette (iOS)
//
// The colors the Now Playing screen paints itself with, derived from the
// track artwork's average color.
//
// The screen is a single dark surface, the way Apple Music's player is: the
// artwork colors set the hue, but brightness is clamped into a narrow dark
// band so white text and controls stay legible over any cover, in either
// color scheme. That is why nothing here takes a `colorScheme` — the player
// deliberately does not follow it.
//

import SwiftUI
import UIKit

struct PlayerPalette: Equatable {
    /// Top-to-bottom background gradient: the surface when there is no
    /// cover, and the tone the blurred cover sits on.
    let gradient: [Color]

    /// The 3x3 color mesh sampled from the cover; nil without artwork.
    var backdropMesh: BackdropMesh?

    /// Always 9 colors for `PlayerBackground`'s 3x3 `MeshGradient`: the cover's
    /// sampled mesh when available, or a fallback mesh from `gradient`.
    var meshColors: [Color] {
        if let mesh = backdropMesh, mesh.colors.count == 9 {
            return mesh.swiftUIColors
        }
        let top = gradient.first ?? Color(white: 0.20)
        let mid = gradient.count > 1 ? gradient[1] : top
        let bottom = gradient.last ?? Color(white: 0.06)
        return [
            top, top, top,
            mid, mid, mid,
            bottom, bottom, bottom
        ]
    }

    /// Primary text and active controls.
    let foreground = Color.white

    /// Titles' secondary line, inactive controls.
    var secondary: Color { .white.opacity(0.55) }

    /// The lyrics / AirPlay / queue row: brighter than `secondary`, which is
    /// too faint for glyphs that are the only way into those panels.
    var accessory: Color { .white.opacity(0.75) }

    /// Filled tracks (scrubber, volume) and the active shuffle/repeat state.
    var control: Color { .white.opacity(0.85) }

    /// Backdrop of the round glyph buttons in the title row.
    var chip: Color { .white.opacity(0.16) }

    static let neutral = PlayerPalette(gradient: [
        Color(white: 0.20),
        Color(white: 0.12),
        Color(white: 0.06)
    ])

    /// Synchronous palette from the warm color cache; nil when artwork colors
    /// are off or the cache hasn't computed this artwork yet. The first Now
    /// Playing frame paints from this so the zoom doesn't flash neutral.
    @MainActor
    static func cachedPalette(for track: Track?, useArtworkColors: Bool) -> PlayerPalette? {
        guard useArtworkColors, let track,
              let cached = track.cachedAverageArtworkColor, let average = cached.first,
              let mesh = PlayerBackdrop.cached(for: track) else { return nil }
        var palette = palette(from: average)
        palette.backdropMesh = mesh
        return palette
    }

    @MainActor
    static func make(for track: Track?, useArtworkColors: Bool) async -> PlayerPalette {
        if let cached = cachedPalette(for: track, useArtworkColors: useArtworkColors) {
            return cached
        }
        guard useArtworkColors, let track else { return neutral }
        guard let average = await track.loadAverageArtworkColor().first else { return neutral }
        var palette = palette(from: average)
        palette.backdropMesh = await PlayerBackdrop.load(for: track)
        return palette
    }

    /// Apple Music paints the player in one tone: the cover's average color,
    /// its hue kept, its saturation lifted, its brightness pinned and falling
    /// off towards the bottom. The most saturated patch of the cover, or a
    /// second, contrasting one, would split the surface into bands of
    /// unrelated colors — a pink top over a teal bottom on a desert cover.
    private static func palette(from average: PlatformColor) -> PlayerPalette {
        PlayerPalette(gradient: [
            surface(average, brightness: 0.40, saturationScale: 1),
            surface(average, brightness: 0.36, saturationScale: 1),
            surface(average, brightness: 0.21, saturationScale: 0.6)
        ])
    }

    /// Saturation doubles and is capped, so a muted cover still reads as its
    /// color and a neon one stays calm; brightness ignores the cover entirely,
    /// so white text and controls stay legible on any of them.
    private static func surface(_ color: UIColor, brightness: CGFloat, saturationScale: CGFloat) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, value: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &value, alpha: &alpha)
        return Color(
            hue: Double(hue),
            saturation: Double(min(saturation * 2, 0.75) * saturationScale),
            brightness: Double(brightness)
        )
    }
}
