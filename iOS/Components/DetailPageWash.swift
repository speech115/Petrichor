//
// DetailPageWash (iOS)
//
// Full-bleed artwork wash behind playlist/album detail lists — the Music
// iOS 26.4 look: color from the cover fills the page while text stays
// system primary/secondary (black or white). Honors a nil tint when
// useArtworkColors is off or no dominant color exists.
//

import SwiftUI

extension View {
    /// `base` replaces the system background under the wash.
    func detailPageWash(_ tint: Color?, base: Color? = nil) -> some View {
        modifier(DetailPageWashModifier(tint: tint, base: base))
    }

    /// Apple Music's Favorite Songs page surface: light-grey `#ECEEEF` full
    /// page in Light Mode; in Dark Mode, `#ECEEEF` behind the whole hero star,
    /// melting into `#2C2E2D` under the title and controls. The wash scrolls
    /// away with the header.
    func favoritesPageSurface(scroll: FavoritesHeroScroll) -> some View {
        modifier(FavoritesPageSurfaceModifier(scroll: scroll))
    }
}

private struct FavoritesPageSurfaceModifier: ViewModifier {
    let scroll: FavoritesHeroScroll
    @Environment(\.colorScheme)
    private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                if colorScheme == .dark {
                    ZStack {
                        FavoritesDarkHeroWash.page
                        FavoritesDarkHeroWash(scroll: scroll)
                    }
                    .ignoresSafeArea()
                } else {
                    Color.appleFavoritesBackground
                        .ignoresSafeArea()
                }
            }
    }
}

/// Separate view so reading `scroll.offset` only updates the dark-mode hero
/// wash and never invalidates the track list on every scroll frame.
private struct FavoritesDarkHeroWash: View {
    static let page = Color(red: 0.173, green: 0.180, blue: 0.176)

    let scroll: FavoritesHeroScroll

    /// Measured on Apple Music's Favorite Songs page (iPhone 16 Pro Max),
    /// as fractions of the screen height.
    private static let stops: [Gradient.Stop] = [
        .init(color: .appleFavoritesBackground, location: 0.33),
        .init(color: Color(red: 0.890, green: 0.898, blue: 0.902), location: 0.36),
        .init(color: Color(red: 0.788, green: 0.796, blue: 0.804), location: 0.40),
        .init(color: Color(red: 0.631, green: 0.639, blue: 0.647), location: 0.44),
        .init(color: Color(red: 0.471, green: 0.478, blue: 0.482), location: 0.48),
        .init(color: Color(red: 0.325, green: 0.333, blue: 0.341), location: 0.52),
        .init(color: Color(red: 0.235, green: 0.243, blue: 0.251), location: 0.56),
        .init(color: Color(red: 0.184, green: 0.192, blue: 0.200), location: 0.60),
        .init(color: page, location: 0.64)
    ]

    var body: some View {
        let offset = scroll.offset
        LinearGradient(stops: Self.stops, startPoint: .top, endPoint: .bottom)
            .offset(y: -offset)
            // Pulled down, the wash leaves the top edge with the header.
            .background(alignment: .top) {
                Color.appleFavoritesBackground.frame(height: max(-offset, 0))
            }
    }
}

private struct DetailPageWashModifier: ViewModifier {
    let tint: Color?
    let base: Color?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                ZStack {
                    base ?? Color(.systemBackground)
                    if let tint {
                        LinearGradient(
                            colors: [
                                tint.opacity(0.55),
                                tint.opacity(0.28),
                                tint.opacity(0.12),
                                tint.opacity(0.04),
                                .clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
                .ignoresSafeArea()
            }
    }
}

// MARK: - Fill

extension View {
    /// Apple Music's album and artist pages: the whole page in the cover's
    /// color, text white on a dark color and black on a light one.
    func detailPageFill(_ tint: Color?) -> some View {
        modifier(DetailPageFillModifier(tint: tint))
    }
}

private struct DetailPageFillModifier: ViewModifier {
    let tint: Color?
    @Environment(\.colorScheme)
    private var systemScheme

    func body(content: Content) -> some View {
        let fill = tint.map(PageFill.init)
        content
            .scrollContentBackground(.hidden)
            .background {
                (fill?.color ?? Color(.systemBackground))
                    .ignoresSafeArea()
            }
            // Always set, never branched: the tint arrives after the first
            // frame and a branch would rebuild the list under the reader.
            .environment(\.colorScheme, fill?.scheme ?? systemScheme)
    }
}

/// The cover color pushed away from the middle so text on it clears 4.5:1:
/// darker under white text, lighter under black.
struct PageFill {
    let color: Color
    let scheme: ColorScheme

    init(tint: Color) {
        let isLight = Self.luminance(of: tint) > 0.5
        scheme = isLight ? .light : .dark
        color = tint.mix(with: isLight ? .white : .black, by: 0.4)
    }

    /// WCAG relative luminance of the color's sRGB components.
    static func luminance(of color: Color) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        func linear(_ value: CGFloat) -> Double {
            let value = Double(value)
            return value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
