import SwiftUI

/// A row that opens a whole center section (Home, Discover).
struct SectionSidebarItem: SidebarItem {
    let section: Sections

    /// Stable per section, so hover and selection survive a redraw.
    var id: UUID {
        let index = UInt8(Sections.allCases.firstIndex(of: section) ?? 0)
        return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, index))
    }

    var title: String { section.label }
    var subtitle: String? { nil }
    var icon: String? { section.icon }
}

/// A row that opens the library browser on one column (Artists, Albums…).
struct LibrarySidebarRowItem: SidebarItem {
    let filterType: LibraryFilterType

    var id: UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, UInt8(filterType.stableIndex)))
    }

    var title: String { filterType.pluralDisplayName }
    var subtitle: String? { nil }
    /// Outline glyphs in the Music app's manner rather than the browser's filled ones.
    var icon: String? {
        switch filterType {
        case .artists: return "music.microphone"
        case .albums: return "square.stack"
        case .albumArtists: return "person.2"
        case .composers: return "music.quarternote.3"
        case .genres: return "guitars"
        case .decades, .years: return "calendar"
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
struct SidebarRowLabel<Item: SidebarItem>: View {
    let item: Item

    var body: some View {
        Label {
            Text(item.title)
                .lineLimit(1)
                .help(item.title)
        } icon: {
            switch item.artwork {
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
            case .playlistCover(.appleFavorites):
                // The Music app lists Favorite Songs with a starred square, not its cover.
                Image(systemName: "star.square")
            case .playlistCover(let cover):
                PlaylistCoverView(cover: cover, cornerRadius: 3)
                    .frame(width: 20, height: 20)
            case nil:
                symbol
            }
        }
    }

    /// The sidebar's own tint: the accent color, white on the selected row, as
    /// the Music app draws its sidebar glyphs.
    @ViewBuilder private var symbol: some View {
        let icon = item.icon ?? Icons.musicNoteList
        Group {
            if icon.hasPrefix("custom.") {
                Image(icon)
            } else {
                Image(systemName: icon)
            }
        }
    }
}
