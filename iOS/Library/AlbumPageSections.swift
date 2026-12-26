//
// AlbumPageSections (iOS)
//
// Header, footer, metadata formatting, and credit resolution for AlbumPage.
//

import SwiftUI

extension AlbumPage {
    // MARK: - Header

    func header(tracks: [Track]) -> some View {
        VStack(spacing: 0) {
            artwork
                .frame(width: 280, height: 280)
                .padding(.top, 8)

            Text(album.displayName)
                .font(.title2.weight(.bold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.top, 20)

            if let credit {
                artistLink(credit)
            }

            if let meta = Self.meta(album: album, tracks: tracks) {
                Text(meta)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }

            actionRow(tracks: tracks)
                .padding(.top, 18)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    /// The whole credit as written, opening the first credited artist's page.
    @ViewBuilder
    private func artistLink(_ credit: Credit) -> some View {
        let label = Text(credit.text)
            .font(.title2)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.top, 2)
        if credit.artist != nil {
            // A Button, not a NavigationLink: inside a List row a link turns
            // the whole line into a disclosure row with a chevron.
            Button { showingArtist = true } label: {
                // Accent on the plain page, as Apple Music; on a filled page
                // the accent loses to the fill, so the text stays primary.
                label.foregroundStyle(appearance.headerTint == nil ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)
        } else {
            label.foregroundStyle(Color.secondaryText)
        }
    }

    private func actionRow(tracks: [Track]) -> some View {
        HStack(spacing: 16) {
            Button { shuffleAll(tracks) } label: {
                HeroCircleLabel(systemImage: Icons.shuffleFill)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Shuffle"))

            HeroPlayButton { playAll(tracks) }

            moreMenu(tracks: tracks)
        }
        .frame(maxWidth: 360)
        // Inert, not dimmed, for the instant before the tracks arrive.
        .allowsHitTesting(!tracks.isEmpty)
    }

    private func moreMenu(tracks: [Track]) -> some View {
        Menu {
            Button {
                ToastCenter.shared.enqueue(tracks, playNext: true, playlistManager: playlistManager)
            } label: {
                Label(String(localized: "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                ToastCenter.shared.enqueue(tracks, playNext: false, playlistManager: playlistManager)
            } label: {
                Label(String(localized: "Add to Queue"), systemImage: "text.append")
            }
            if let albumId = album.albumId {
                let pin = HomePin.album(albumId)
                let isPinned = HomePinStore.shared.isPinned(pin)
                Divider()
                Button {
                    HomePinStore.shared.toggle(pin)
                } label: {
                    Label(
                        isPinned ? String(localized: "Unpin from Home") : String(localized: "Pin to Home"),
                        systemImage: isPinned ? "pin.slash" : "pin"
                    )
                }
            }
        } label: {
            HeroCircleLabel(systemImage: "ellipsis")
        }
        // A Menu label takes the accent color; the glyph is primary here.
        .tint(.primary)
        .accessibilityLabel(String(localized: "More"))
    }

    private var artwork: some View {
        ArtworkTile(
            // The thumbnail fills in while the full cover loads.
            data: appearance.artworkData ?? album.displayArtwork ?? appearance.tintSource,
            cacheKey: album.albumId.map(ArtworkCacheKey.albumDetail),
            cornerRadius: 12,
            iconSize: 60,
            maxPixelSize: 720,
            // The header names the album under the cover; decoration only.
        )
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
    }

    /// "Electronic · 2010 · Lossless": the album's most common genre, its
    /// year, and Lossless when every track is. Nil when none is known.
    private static func meta(album: AlbumEntity, tracks: [Track]) -> String? {
        var parts: [String] = []
        let unknownGenre = LibraryFilterType.genres.localizedUnknownPlaceholder
        let genres = tracks.map(\.displayGenre).filter { !$0.isEmpty && $0 != unknownGenre }
        if let genre = Dictionary(grouping: genres, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            parts.append(genre)
        }
        if let year = TrackCountText.year(album) {
            parts.append(year)
        }
        if !tracks.isEmpty, tracks.allSatisfy(\.isLossless) {
            parts.append(String(localized: "Lossless"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Footer

    @ViewBuilder
    func footer(tracks: [Track]) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                if let year = TrackCountText.year(album) {
                    Text(year)
                }
                Text(Self.countAndLength(tracks))
            }
            .font(.subheadline)
            .foregroundColor(.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }

        if let artist = primaryArtist, !moreByArtist.isEmpty {
            Section {
                AlbumCarousel(albums: moreByArtist, zoomNamespace: zoomNamespace)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } header: {
                Text(String(localized: "More by \(LibraryFilterType.albumArtists.localizedDisplay(artist))"))
                    .font(.title3.weight(.bold))
                    // Explicit: a list header otherwise dims its text to secondary.
                    .foregroundStyle(Color.primary)
                    .textCase(nil)
            }
        }
    }

    /// "12 songs, 47 minutes", the running time in the locale's own words.
    private static func countAndLength(_ tracks: [Track]) -> String {
        let seconds = Int(tracks.reduce(0) { $0 + $1.duration })
        let length = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return "\(TrackCountText.songs(tracks.count)), \(length)"
    }

    /// The header's artist line and the artist it opens.
    struct Credit {
        let text: String
        /// Nil for a compilation: "Various Artists" is nobody's page.
        let artist: String?
    }

    /// The album artist as credited, or, when the album has none, the
    /// tracks' artist, so untagged albums still name and link someone.
    var credit: Credit? {
        if let name = albumArtist {
            return Credit(
                text: LibraryFilterType.albumArtists.localizedDisplay(name),
                artist: isCompilation ? nil : primaryArtist
            )
        }
        let unknown = LibraryFilterType.artists.unknownPlaceholder
        guard let name = tracks.first?.artist, !name.isEmpty, name != unknown else { return nil }
        let first = ArtistParser.parse(name, unknownPlaceholder: unknown, role: LibraryFilterType.artists.artistRole).first
        return Credit(text: LibraryFilterType.artists.localizedDisplay(name), artist: first)
    }

    private var albumArtist: String? {
        guard let name = album.artistName, !name.isEmpty,
              name != LibraryFilterType.albumArtists.unknownPlaceholder else { return nil }
        return name
    }

    private var isCompilation: Bool {
        albumArtist?.caseInsensitiveCompare("Various Artists") == .orderedSame
    }

    /// The first credited album artist: a shelf for "A & B" would match no one.
    /// Album artist, not track performer: a compilation credited to "Various
    /// Artists" must not list albums where some guest merely appears, and
    /// gets no shelf at all - its "other albums" are unrelated compilations.
    var primaryArtist: String? {
        guard let name = albumArtist, !isCompilation else { return nil }
        return ArtistParser.parse(
            name,
            unknownPlaceholder: LibraryFilterType.albumArtists.unknownPlaceholder,
            role: LibraryFilterType.albumArtists.artistRole
        ).first
    }
}
