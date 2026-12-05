import SwiftUI

/// The album, artist and playlist pages share one look, after the Music app:
/// a large cover, a bold title, round Shuffle beside a filled Play capsule,
/// and the cover's colors washing the page.
enum DetailPageStyle {
    static let artworkSize: CGFloat = 270
    static let artworkCornerRadius: CGFloat = 8
    static let titleFont = Font.system(size: 26, weight: .bold)
    static let actionSpacing: CGFloat = 6
    /// The actions' label size: the Music app's Play text matches 14 pt to
    /// the pixel; a stock button's own label is 13.
    static let actionFont = Font.system(size: 14)
    /// Play's triangle runs larger than its text: 16 pt matches the Music
    /// app's glyph height.
    static let playIconFont = Font.system(size: 16, weight: .bold)
    /// A cover header's inset from the sidebar. On top the Music app sets
    /// the cover right under the toolbar; the column titles start 37 pt
    /// below the actions.
    static let coverHeaderInsets = EdgeInsets(top: 0, leading: 40, bottom: 37, trailing: 40)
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

/// The detail pages' actions as in the Music app: a round Shuffle, then a
/// prominent Play tinted with the text color. Both are stock bordered
/// buttons, so they turn gray in an inactive window, as the Music app's do.
struct PlayShuffleButtons<Extra: View>: View {
    let onPlay: () -> Void
    let onShuffle: () -> Void
    var isDisabled = false
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        HStack(spacing: DetailPageStyle.actionSpacing) {
            Button(action: onShuffle) {
                Label("Shuffle", systemImage: Icons.shuffleFill)
            }
            .labelStyle(RoundActionLabelStyle())
            .buttonBorderShape(.circle)
            .help("Shuffle")
            .disabled(isDisabled)

            Button(action: onPlay) {
                Label {
                    Text("Play").font(DetailPageStyle.actionFont.bold())
                } icon: {
                    Image(systemName: Icons.playFill).font(DetailPageStyle.playIconFont)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(platformColor: .textColor))
            .buttonBorderShape(.capsule)
            .disabled(isDisabled)

            // Edit stays enabled on an empty playlist: it is how one gets filled.
            extra()
                .labelStyle(RoundActionLabelStyle())
                .buttonBorderShape(.circle)
        }
        .controlSize(.extraLarge)
    }
}

/// A round action shows its icon alone, a size up from the text, as the
/// Music app's Shuffle does. A button sizes itself by the label, not by an
/// outer `.font`, so the style sets it on the icon.
private struct RoundActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .font(DetailPageStyle.actionFont)
                .imageScale(.large)
        }
        .labelStyle(.iconOnly)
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
