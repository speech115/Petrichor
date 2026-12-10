//
// LibraryScreenCache (iOS)
//
// Prepared list presentations survive navigation. Only metadata and the first
// screen of decoded covers are warmed; the image cache retains its own budget.
// Main-actor ownership protects the snapshots, while queries, grouping and
// ImageIO decoding run away from the UI. A library revision invalidates reads.
//

import SwiftUI

@MainActor
final class LibraryScreenCache: ObservableObject {
    static let shared = LibraryScreenCache()
    static let visibleArtworkLimit = 16
    private static let snapshotLimit = 16
    private static let trackBudget = 40_000
    private static let recentTracksFetchLimit = 100
    private static let recentAlbumLimit = 10

    struct HomeFeed: Sendable {
        let heavyRotation: [AlbumEntity]
        let recentlyAdded: [AlbumEntity]
        let rediscover: [AlbumEntity]
        let favoriteArtists: [ArtistEntity]
    }

    private(set) var recentAlbums: [AlbumEntity]?
    private var recentAlbumsRevision = -1
    private(set) var homeFeed: HomeFeed?
    private var homeFeedRevision = -1
    /// One in-flight run per preparation identity: the launch sequence and the
    /// screens' own `.task`s ask for the same preparation, and the second
    /// caller joins the first instead of decoding the same covers again.
    private var preparations: [String: Task<Void, Never>] = [:]
    @Published private(set) var playlistPreviews: [UUID: [Track]] = [:]
    private(set) var playlistPreviewIdentity: String?

    struct Tracks: Sendable {
        let rows: [Track]
        let sections: [IndexedSection<Track>]
    }

    struct Category: Sendable {
        let items: [LibraryFilterItem]
        let sections: [IndexedSection<LibraryFilterItem>]
    }

    /// One cover to decode into the shared row cache.
    struct ArtworkDecode: Sendable {
        var data: Data?
        let cacheKey: String
        let maxPixelSize: CGFloat
        var loader: ArtworkDataLoader?
    }

    @Published private(set) var trackRevision = 0
    private var revision = -1
    private var tracks: [AnyHashable: Tracks] = [:]
    private var recency: [AnyHashable] = []
    private var categories: [LibraryFilterType: Category] = [:]

    func trackList(_ identity: AnyHashable, revision: Int) -> Tracks? {
        invalidate(ifNeeded: revision)
        return tracks[identity]
    }

    func category(_ type: LibraryFilterType, revision: Int) -> Category? {
        invalidate(ifNeeded: revision)
        return categories[type]
    }

    func store(_ snapshot: Tracks, identity: AnyHashable, revision: Int) {
        invalidate(ifNeeded: revision)
        recency.removeAll { $0 == identity }
        recency.append(identity)
        tracks[identity] = snapshot
        while recency.count > Self.snapshotLimit || tracks.values.reduce(0, { $0 + $1.rows.count }) > Self.trackBudget {
            tracks.removeValue(forKey: recency.removeFirst())
        }
    }

    func store(_ snapshot: Category, type: LibraryFilterType, revision: Int) {
        invalidate(ifNeeded: revision)
        categories[type] = snapshot
    }

    /// Favorite changes do not replace LibraryManager.tracks, but cached
    /// rows and Home shelves still need fresh state when revisiting a screen.
    func invalidateTrackLists() {
        tracks.removeAll()
        recency.removeAll()
        homeFeedRevision = -1
        trackRevision += 1
    }

    /// Listening history (play counts / lastPlayedDate) changes without bumping
    /// `libraryRevision`; drop cached Home shelves (Recently Played + secondary
    /// feed) so they recompute on the next visit.
    func invalidateHomeFeed() {
        recentAlbumsRevision = -1
        homeFeedRevision = -1
    }

    private func invalidate(ifNeeded revision: Int) {
        guard self.revision != revision else { return }
        self.revision = revision
        tracks.removeAll()
        recency.removeAll()
        categories.removeAll()
    }

    func applyPlaylistPreviews(_ previews: [UUID: [Track]], identity: String) {
        playlistPreviews = previews
        playlistPreviewIdentity = identity
    }

    /// Runs `work` once per `key`; concurrent callers await the same run.
    /// The run is unstructured, so a caller's cancellation does not abandon
    /// it halfway for the others; its revision checks guard what it stores.
    func joinPreparation(_ key: String, _ work: @escaping @MainActor () async -> Void) async {
        if let running = preparations[key] {
            await running.value
            return
        }
        let task = Task { await work() }
        preparations[key] = task
        await task.value
        preparations[key] = nil
    }

    /// Home's first frame needs both the shelf geometry and decoded covers.
    /// This bounded read runs before the tab interface is presented; later
    /// refreshes keep the previous shelf visible until its replacement is ready.
    func prepareRecentAlbums(_ library: LibraryManager) async -> [AlbumEntity]? {
        let revision = library.libraryRevision
        if recentAlbumsRevision == revision, let cached = recentAlbums {
            return cached
        }
        let albumEntities = library.albumEntities
        let fetchLimit = Self.recentTracksFetchLimit
        let albumLimit = Self.recentAlbumLimit
        let albums = await Task.detached(priority: .userInitiated) {
            let counts = Dictionary(
                albumEntities.compactMap { album in album.albumId.map { ($0, album.trackCount) } }
            ) { first, _ in first }
            return library.recentlyPlayedAlbums(
                fetchLimit: fetchLimit,
                albumLimit: albumLimit,
                trackCountsByAlbumID: counts
            )
        }.value
        await Self.decode(albums.compactMap { album in
            guard let data = album.displayArtwork, let albumID = album.albumId else { return nil }
            return ArtworkDecode(
                data: data,
                cacheKey: ArtworkCacheKey.album(albumID),
                maxPixelSize: RecentAlbumsShelf.artworkPixelSize
            )
        })
        guard !Task.isCancelled, library.libraryRevision == revision else { return nil }
        recentAlbums = albums
        recentAlbumsRevision = revision
        return albums
    }

    /// Prepares the secondary offline Home shelves in one off-main database pass
    /// and prewarms visible artwork thumbnails.
    func prepareHomeFeed(_ library: LibraryManager) async -> HomeFeed? {
        let revision = library.libraryRevision
        if homeFeedRevision == revision, let cached = homeFeed {
            return cached
        }
        let albumEntities = library.albumEntities
        let recentIDs = Set((recentAlbums ?? []).compactMap(\.albumId))
        let result = await Task.detached(priority: .userInitiated) {
            let counts = Dictionary(
                albumEntities.compactMap { album in album.albumId.map { ($0, album.trackCount) } }
            ) { first, _ in first }
            return library.homeFeedAlbumsAndArtists(
                excludingFromHeavy: recentIDs,
                trackCountsByAlbumID: counts
            )
        }.value

        let feed = HomeFeed(
            heavyRotation: result.heavyRotation,
            recentlyAdded: result.recentlyAdded,
            rediscover: result.rediscover,
            favoriteArtists: result.artists
        )
        await Self.decode(Self.homeFeedDecodes(for: feed))
        guard !Task.isCancelled, library.libraryRevision == revision else { return nil }
        homeFeed = feed
        homeFeedRevision = revision
        return feed
    }

    private static func homeFeedDecodes(for feed: HomeFeed) -> [ArtworkDecode] {
        let topPickDecodes = [feed.heavyRotation.first, feed.rediscover.first]
            .compactMap { album -> ArtworkDecode? in
                guard let album, let data = album.displayArtwork, let albumID = album.albumId else { return nil }
                return ArtworkDecode(data: data, cacheKey: ArtworkCacheKey.album(albumID), maxPixelSize: 480)
            }
        let albumDecodes = (feed.heavyRotation.prefix(5) + feed.recentlyAdded.prefix(5) + feed.rediscover.prefix(4))
            .compactMap { album -> ArtworkDecode? in
                guard let data = album.displayArtwork, let albumID = album.albumId else { return nil }
                return ArtworkDecode(
                    data: data,
                    cacheKey: ArtworkCacheKey.album(albumID),
                    maxPixelSize: RecentAlbumsShelf.artworkPixelSize
                )
            }
        let artistDecodes = feed.favoriteArtists.prefix(5).compactMap { artist -> ArtworkDecode? in
            guard let data = artist.displayArtwork else { return nil }
            return ArtworkDecode(data: data, cacheKey: ArtworkCacheKey.artist(artist.name), maxPixelSize: 240)
        }
        var seen = Set<String>()
        return (topPickDecodes + albumDecodes + artistDecodes).filter { job in
            seen.insert("\(job.cacheKey)@\(Int(job.maxPixelSize.rounded(.up)))").inserted
        }
    }
}
