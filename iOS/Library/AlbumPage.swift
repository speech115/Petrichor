//
// AlbumPage (iOS)
//
// Album detail page in Apple Music's layout: the page filled with the cover's
// color, the cover, title, the album artist as a link, "genre · year ·
// Lossless", then Shuffle / Play / more. The tracks follow in disc/track
// order; below them year, song count and running time, then a shelf of the
// artist's other albums. Once the header scrolls away, Play moves into the
// navigation bar.
//

import SwiftUI
import UIKit

struct AlbumHeaderAppearance {
    var artworkData: Data?
    var tintSource: Data?
    var headerTint: Color?
    var scrolledAway = false
}

struct AlbumPage: View {
    @EnvironmentObject var libraryManager: LibraryManager
    @EnvironmentObject private var playbackManager: PlaybackManager
    @EnvironmentObject var playlistManager: PlaylistManager

    let album: AlbumEntity
    let zoomNamespace: Namespace.ID
    @State var appearance = AlbumHeaderAppearance()
    @State var moreByArtist: [AlbumEntity] = []
    @State var tracks: [Track] = []
    @State var showingArtist = false

    /// Roughly where the header's Play row passes under the navigation bar.
    private static let headerScrollAway: CGFloat = 420

    var body: some View {
        TrackListScreen(
            identity: AnyHashable(album.id),
            load: { [libraryManager, album] in libraryManager.getTracksForAlbum(album) },
            sectioner: { Self.discSections($0) },
            usesPlainStyle: true,
            showsHeaderWhileLoading: true,
            onRowsChange: { tracks = $0 },
            footer: { tracks in AnyView(footer(tracks: tracks)) },
            header: { tracks in
                header(tracks: tracks)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            },
            row: { track, context in trackRow(track, context: context) }
        )
        .detailPageFill(appearance.headerTint)
        .navigationBarTitleDisplayMode(.inline)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > Self.headerScrollAway
        } action: { _, isAway in
            withAnimation(.snappy) { appearance.scrolledAway = isAway }
        }
        .toolbar {
            if appearance.scrolledAway {
                ToolbarItem(placement: .principal) {
                    Button { playAll(tracks) } label: {
                        Label(String(localized: "Play"), systemImage: Icons.playFill)
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 6)
                    }
                    // Glass, not the accent: red text drowns in a filled page.
                    .buttonStyle(.glass)
                    .disabled(tracks.isEmpty)
                }
            }
        }
        // The full cover last: before the thumbnail migration reaches an
        // album it may be the only image there is.
        .detailHeaderTint(
            cacheID: tintCacheID,
            imageData: appearance.tintSource ?? album.displayArtwork ?? appearance.artworkData,
            tint: $appearance.headerTint
        )
        .task(id: album.albumId) {
            let database = libraryManager.databaseManager
            let albumId = album.albumId
            if album.displayArtwork == nil, let albumId {
                appearance.tintSource = await Task.detached(priority: .userInitiated) {
                    database.getAlbumArtworkThumbnail(albumId: albumId)
                }.value
            }
            if let existing = album.artworkData {
                appearance.artworkData = existing
                return
            }
            appearance.artworkData = await Task.detached(priority: .utility) {
                database.getArtworkData(albumId: albumId, trackId: nil)
            }.value
        }
        .task(id: album.id) {
            await loadMoreByArtist()
        }
        .navigationDestination(isPresented: $showingArtist) {
            if let artist = credit?.artist {
                ArtistPage(artistName: artist, zoomNamespace: zoomNamespace)
            }
        }
    }

    /// Disc sections with "Disc N" headers, or one headerless section when the
    /// album is a single disc.
    nonisolated private static func discSections(_ tracks: [Track]) -> [IndexedSection<Track>] {
        let discs = Dictionary(grouping: tracks) { $0.discNumber ?? 1 }
            .sorted { $0.key < $1.key }
        if discs.count > 1 {
            return discs.map { IndexedSection(key: String(localized: "Disc \($0.key)"), items: $0.value) }
        }
        return [IndexedSection(key: "", items: tracks)]
    }

    /// Matches the Now Playing color-cache key ("album-<id>") so an album whose
    /// colors were already extracted for the player hits the warm cache here.
    private var tintCacheID: String {
        album.albumId.map(ArtworkCacheKey.album) ?? album.id.uuidString
    }

    private func loadMoreByArtist() async {
        guard let artist = primaryArtist else { return }
        let libraryManager = libraryManager
        let current = album
        let albums = await Task.detached(priority: .utility) {
            AlbumCarousel.albums(from: libraryManager.getTracksBy(filterType: .albumArtists, value: artist))
                .filter { other in
                    if let id = current.albumId { return other.albumId != id }
                    return other.name != current.name
                }
        }.value
        guard !Task.isCancelled else { return }
        moreByArtist = albums
    }

    // MARK: - Track Sections

    private func trackRow(_ track: Track, context: [Track]) -> some View {
        TrackRow(
            track: track,
            onPlay: { play(track, in: context) },
            playlistManager: playlistManager,
            libraryManager: libraryManager,
            playbackManager: playbackManager,
            showsTrackNumber: Track.hasPlausibleTrackNumbers(context)
        )
        .equatable()
        .songRowListStyle()
        .listRowBackground(Color.clear)
    }

    // MARK: - Playback

    private func play(_ track: Track, in context: [Track]) {
        playlistManager.play(track, source: .library(context: context))
    }

    func playAll(_ tracks: [Track]) {
        playlistManager.playLibrary(tracks)
    }

    func shuffleAll(_ tracks: [Track]) {
        playlistManager.shuffleLibrary(tracks)
    }
}
