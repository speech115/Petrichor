import SwiftUI

extension LibraryFilterType {
    /// Outline glyphs in the Music app's manner rather than the browser's filled ones.
    var sidebarIcon: String {
        switch self {
        case .artists: "music.microphone"
        case .albums: "square.stack"
        case .albumArtists: "person.2"
        case .composers: "music.quarternote.3"
        case .genres: "guitars"
        case .decades, .years: "calendar"
        }
    }
}

/// A section title, a step brighter than the list's own header style, as
/// the Music app's sidebar draws them.
struct SidebarSectionHeader: View {
    let text: Text

    var body: some View {
        text.foregroundStyle(.secondary)
    }
}

/// A sidebar row's content; the list draws the highlight.
struct SidebarRowLabel: View {
    let title: String
    let icon: String
    var artwork: PlaylistArtwork?

    var body: some View {
        Label {
            Text(title)
                .lineLimit(1)
                .help(title)
        } icon: {
            switch artwork {
            case .data(let data):
                if let image = PlatformImage(data: data) {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    symbol
                }
            case .cover(.appleFavorites):
                // The Music app lists Favorite Songs with a starred square, not its cover.
                Image(systemName: "star.square")
            case .cover(let cover):
                PlaylistCoverView(cover: cover, cornerRadius: 3)
                    .frame(width: 20, height: 20)
            case nil:
                symbol
            }
        }
    }

    /// The sidebar's own tint: the accent color, white on the selected row, as
    /// the Music app draws its sidebar glyphs.
    private var symbol: Image {
        icon.hasPrefix("custom.") ? Image(icon) : Image(systemName: icon)
    }
}
