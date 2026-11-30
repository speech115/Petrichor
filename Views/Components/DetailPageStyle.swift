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

/// The detail pages' actions as in the Music app: a round glass Shuffle, then
/// Play as a prominent capsule, followed by optional round glass actions (Edit).
/// Uses native macOS 26 `.glass` / `.glassProminent` button styles, falling back
/// to `.bordered` / `.borderedProminent` on macOS 14–15.
struct PlayShuffleButtons<Extra: View>: View {
    let onPlay: () -> Void
    let onShuffle: () -> Void
    var isDisabled = false
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        HStack(spacing: 10) {
            shuffleButton
            playButton
            extraButtons
        }
        .controlSize(.large)
    }

    @ViewBuilder private var shuffleButton: some View {
        let button = Button(action: onShuffle) {
            Image(systemName: Icons.shuffleFill)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 22, height: 22)
        }
        .buttonBorderShape(.circle)
        .help("Shuffle")
        .disabled(isDisabled)

        if #available(macOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var playButton: some View {
        let button = Button(action: onPlay) {
            Label("Play", systemImage: Icons.playFill)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(platformColor: .windowBackgroundColor))
                .padding(.horizontal, 10)
        }
        .buttonBorderShape(.capsule)
        .tint(.primary)
        .disabled(isDisabled)

        if #available(macOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var extraButtons: some View {
        // Edit stays enabled on an empty playlist: it is how one gets filled.
        let content = extra()
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .semibold))
            .buttonBorderShape(.circle)

        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension PlayShuffleButtons where Extra == EmptyView {
    init(onPlay: @escaping () -> Void, onShuffle: @escaping () -> Void, isDisabled: Bool = false) {
        self.init(onPlay: onPlay, onShuffle: onShuffle, isDisabled: isDisabled) { EmptyView() }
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
