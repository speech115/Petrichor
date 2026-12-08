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
    /// page in Light Mode; in Dark Mode, `#ECEEEF` behind the hero star melting
    /// smoothly into `#1C1C1E` behind the title, controls, and track list,
    /// fading out as the star scrolls away.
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
                        Color(red: 0.11, green: 0.11, blue: 0.12)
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
    let scroll: FavoritesHeroScroll

    var body: some View {
        let fade = max(0, 1 - max(scroll.offset, 0) / 260)
        LinearGradient(
            stops: [
                .init(color: .appleFavoritesBackground, location: 0.00),
                .init(color: .appleFavoritesBackground, location: 0.24),
                .init(color: Color(red: 0.56, green: 0.57, blue: 0.58), location: 0.30),
                .init(color: Color(red: 0.27, green: 0.28, blue: 0.29), location: 0.36),
                .init(color: Color(red: 0.14, green: 0.14, blue: 0.15), location: 0.45),
                .init(color: .clear, location: 0.54)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .opacity(fade)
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
