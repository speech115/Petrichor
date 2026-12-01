import SwiftUI

/// The album, artist and playlist pages share one look, after the Music app:
/// a large cover, a bold title, round Shuffle beside a filled Play capsule,
/// and the cover's colors washing the page.
enum DetailPageStyle {
    static let artworkSize: CGFloat = 240
    static let artworkCornerRadius: CGFloat = 8
    static let titleFont = Font.system(size: 26, weight: .bold)
}

extension View {
    /// The Music app's cover frame: a hairline edge, so a light cover still
    /// reads against the page, and a soft shadow under it.
    func detailArtworkFrame() -> some View {
        frame(width: DetailPageStyle.artworkSize, height: DetailPageStyle.artworkSize)
            .clipShape(RoundedRectangle(cornerRadius: DetailPageStyle.artworkCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DetailPageStyle.artworkCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 4)
    }

    /// Circular artist portrait frame matching `detailArtworkFrame()`.
    func detailArtistArtworkFrame() -> some View {
        frame(width: DetailPageStyle.artworkSize, height: DetailPageStyle.artworkSize)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 4)
    }
}

/// The detail pages' actions as in the Music app: a round gray Shuffle disc,
/// then a solid high-contrast Play capsule, followed by optional round actions (Edit).
struct PlayShuffleButtons<Extra: View>: View {
    let onPlay: () -> Void
    let onShuffle: () -> Void
    var isDisabled = false
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onShuffle) {
                Image(systemName: Icons.shuffleFill)
            }
            .buttonStyle(RoundActionButtonStyle())
            .help("Shuffle")
            .disabled(isDisabled)

            Button(action: onPlay) {
                Label("Play", systemImage: Icons.playFill)
            }
            .buttonStyle(PlayCapsuleButtonStyle())
            .disabled(isDisabled)

            // Edit stays enabled on an empty playlist: it is how one gets filled.
            extra()
                .labelStyle(.iconOnly)
                .buttonStyle(RoundActionButtonStyle())
        }
    }
}

extension PlayShuffleButtons where Extra == EmptyView {
    init(onPlay: @escaping () -> Void, onShuffle: @escaping () -> Void, isDisabled: Bool = false) {
        self.init(onPlay: onPlay, onShuffle: onShuffle, isDisabled: isDisabled) { EmptyView() }
    }
}

/// Play: the label color filled in, the page color for its text, so it is
/// black on light pages and white on dark ones, matching Apple Music.
private struct PlayCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled)
    private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color(platformColor: .windowBackgroundColor))
            .padding(.horizontal, 22)
            .frame(height: 36)
            .background(Capsule().fill(Color.primary))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
            .contentShape(Capsule())
    }
}

/// Shuffle, Edit: a flat gray disc with the glyph in the label color, matching Apple Music.
private struct RoundActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled)
    private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(Circle())
    }
}

extension View {
    /// The window background with the cover's colors washing the page from the
    /// window's top edge and fading out downward, as on the iPhone detail pages.
    func artworkWash(_ colors: [Color]) -> some View {
        background {
            ZStack {
                Color(platformColor: .windowBackgroundColor)
                if !colors.isEmpty {
                    GradientBackground(colors: colors)
                        .mask(LinearGradient(colors: [.black, .black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                        .transaction { $0.animation = nil }
                }
            }
            // Up to the window's top edge: no blank title-bar strip above the wash.
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}
