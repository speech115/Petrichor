//
// HomeTopPicksShelf (iOS)
//
// Tall Top Picks editorial cards for Home, extracted from HomeShelfViews so
// both shelf files remain below SwiftLint's limits.
//

import SwiftUI

struct HomeTopPickItem: Identifiable {
    enum ArtworkKind {
        case album(AlbumEntity)
        case mosaic([Data])
    }

    let id: String
    let eyebrow: String
    let title: String
    let subtitle: String
    let artwork: ArtworkKind
    let destination: LibraryDestination?
    let zoomID: DetailZoomID?
    let onPlay: () -> Void
}

struct HomeTopPicksShelf: View {
    let items: [HomeTopPickItem]
    let zoomNamespace: Namespace.ID

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize

    private static let cardWidth: CGFloat = 196
    private static let cornerRadius: CGFloat = 14
    private var lineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: String(localized: "Top Picks"))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        topPickCard(item)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    @ViewBuilder
    private func topPickCard(_ item: HomeTopPickItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.eyebrow)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.72))
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)

            cardBody(item)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 6)
        }
        .frame(width: Self.cardWidth, alignment: .leading)
    }

    @ViewBuilder
    private func cardBody(_ item: HomeTopPickItem) -> some View {
        VStack(spacing: 0) {
            cardArtworkWithPlay(item)
            if let destination = item.destination {
                NavigationLink(value: destination) {
                    cardFooter(item)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: item.onPlay) {
                    cardFooter(item)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func cardArtworkWithPlay(_ item: HomeTopPickItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let destination = item.destination {
                NavigationLink(value: destination) {
                    cardArtwork(item)
                        .frame(width: Self.cardWidth, height: Self.cardWidth)
                        .modifier(OptionalZoomSource(zoomID: item.zoomID, namespace: zoomNamespace, cornerRadius: 0))
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)
            } else {
                Button(action: item.onPlay) {
                    cardArtwork(item)
                        .frame(width: Self.cardWidth, height: Self.cardWidth)
                }
                .buttonStyle(HomeTilePressStyle())
                .accessibilityHidden(true)
            }

            Button(action: item.onPlay) {
                Image(systemName: Icons.playFill)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    .contentShape(Circle())
            }
            .buttonStyle(HomeTilePressStyle())
            .accessibilityLabel(String(localized: "Play \(item.title)"))
            .padding(10)
        }
    }

    @ViewBuilder
    private func cardArtwork(_ item: HomeTopPickItem) -> some View {
        switch item.artwork {
        case .album(let album):
            ArtworkTile(
                data: album.displayArtwork,
                cacheKey: album.albumId.map(ArtworkCacheKey.album),
                cornerRadius: 0,
                iconSize: 44,
                maxPixelSize: 480
            )
        case .mosaic(let covers):
            ArtworkMosaic(covers: covers, cornerRadius: 0)
        }
    }

    /// Solid deep charcoal footer guarantees WCAG AA (>12:1) text contrast
    /// regardless of the cover's dominant brightness.
    private func cardFooter(_ item: HomeTopPickItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.headline)
                .foregroundStyle(Color.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.subtitle)
                .font(.footnote)
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.cardWidth, alignment: .leading)
        .frame(minHeight: 58, alignment: .leading)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .accessibilityElement(children: .combine)
    }
}

private struct OptionalZoomSource: ViewModifier {
    let zoomID: DetailZoomID?
    let namespace: Namespace.ID
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let zoomID {
            content.detailZoomSource(zoomID, in: namespace, cornerRadius: cornerRadius)
        } else {
            content
        }
    }
}
