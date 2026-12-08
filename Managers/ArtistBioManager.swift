//
//  ArtistBioManager.swift
//  Petrichor
//
//  Handles fetching artist photos and bios and storing them in the database.
//  Apple Music comes first for both; MusicBrainz/Wikidata and TMDB (photos)
//  and Last.fm (bios) fill in for an artist Apple Music has nothing on.
//

import Foundation

/// An `actor`, not a `@MainActor` class: this is a background network worker
/// (rate-limited MusicBrainz/Wikidata/TMDB/Last.fm fetches), and its only
/// mutable state (`fetchTask`, the per-service rate-limit timestamps) is
/// touched exclusively from its own async methods - exactly what an actor is
/// for. `isArtistInfoFetchEnabled`/`tmdbReadAccessToken`/`lastfmApiKey` stay
/// `nonisolated`: they read `UserDefaults`/`Bundle` (both thread-safe) and
/// never touch actor-isolated storage, so callers on other threads (DM*
/// background scan code) can keep reading them synchronously.
actor ArtistBioManager {
    // MARK: - Singleton

    static let shared = ArtistBioManager()

    /// Minimum image size in bytes to filter out placeholder/silhouette images
    static let minimumImageSize = 15_000

    private enum UserDefaultsKeys {
        static let artistInfoFetchEnabled = "artistInfoFetchEnabled"
        static let lastFetchStart = "artistInfoFetchLastStart"
    }

    /// A run walks every artist still without a photo at about one request a
    /// second; every launch and every library reload used to start one from
    /// the top, and the same artists were asked again and again (11 000
    /// requests in a week on one phone). One run per this interval is enough.
    private static let minimumRunInterval: TimeInterval = 4 * 60 * 60
    private static let maxConsecutiveFailures = 10

    // MARK: - Properties

    private var fetchTask: Task<Void, Never>?
    var lastMusicBrainzRequest: Date?
    var lastWikimediaRequest: Date?
    var lastTMDBRequest: Date?
    var lastLastFMRequest: Date?
    var lastITunesRequest: Date?
    var lastAppleMusicPageRequest: Date?
    var lastDeezerRequest: Date?
    /// Requests that failed at the transport level (offline, DNS, timeout),
    /// as opposed to answering "nothing found". Drives the offline breaker.
    var networkErrors = 0

    nonisolated var tmdbReadAccessToken: String? {
        Bundle.main.object(forInfoDictionaryKey: "TMDB_READ_ACCESS_TOKEN") as? String
    }

    nonisolated var lastfmApiKey: String? {
        Bundle.main.object(forInfoDictionaryKey: "LASTFM_API_KEY") as? String
    }

    nonisolated var isArtistInfoFetchEnabled: Bool {
        UserDefaults.standard.bool(forKey: UserDefaultsKeys.artistInfoFetchEnabled)
    }

    // MARK: - Initialization

    private init() {}

    // MARK: - Types

    struct ImageResult {
        let imageData: Data
        let imageUrl: String
        let source: String
    }

    // MARK: - Public Methods

    /// `nonisolated` so every existing call site (UI actions, `LibraryManager`
    /// post-scan hooks) can keep firing this synchronously instead of awaiting
    /// a background kickoff. The actual `fetchTask` bookkeeping is isolated
    /// actor state, so it happens in `startFetchingMissingArtistImages` below.
    nonisolated func fetchMissingArtistImages(using libraryManager: LibraryManager) {
        Task {
            await startFetchingMissingArtistImages(using: libraryManager)
        }
    }

    private func startFetchingMissingArtistImages(using libraryManager: LibraryManager) {
        // Checked before the cancel: a second trigger (scan, refresh, Settings)
        // must leave a run that started recently alone, not cut it short and
        // then refuse to start another.
        let lastStart = UserDefaults.standard.object(forKey: UserDefaultsKeys.lastFetchStart) as? Date
        let now = Date()
        let dueAfterDeezer = lastStart.map { $0 < ArtistInfoSource.deezerSince } ?? true
        guard dueAfterDeezer || ArtistInfoSource.isRunDue(lastStart: lastStart, now: now, interval: Self.minimumRunInterval) else {
            Logger.info("Artist info fetch ran recently, skipping")
            return
        }
        fetchTask?.cancel()

        let databaseManager = libraryManager.databaseManager
        fetchTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runFetchLoop(databaseManager: databaseManager)
        }
    }

    private func runFetchLoop(databaseManager: DatabaseManager) async {
        guard isArtistInfoFetchEnabled else {
            Logger.info("Artist info fetching is disabled")
            return
        }

        let artists = databaseManager.getArtistsNeedingImageOrBio()
        guard !artists.isEmpty else {
            Logger.info("No artists need fetching")
            return
        }
        // Stamped only once there is work: before the first scan the query
        // is empty, and that attempt must not consume the interval.
        UserDefaults.standard.set(Date(), forKey: UserDefaultsKeys.lastFetchStart)
        Logger.info("Starting fetch for \(artists.count) artists")

        // Stop a doomed run (offline / APIs down) instead of timing out on every
        // artist. Only transport errors count: an empty answer means the artist
        // has no data there, which is stamped and retried in 7 days.
        var consecutiveFailures = 0
        for artist in artists {
            guard !Task.isCancelled, isArtistInfoFetchEnabled else {
                Logger.info("Fetch stopped")
                break
            }
            if await processArtist(artist, databaseManager: databaseManager, consecutiveFailures: &consecutiveFailures) {
                Logger.warning("Stopping artist fetch after \(Self.maxConsecutiveFailures) consecutive network failures")
                break
            }
        }
        Logger.info("Finished fetch")
    }

    private func processArtist(
        _ artist: ArtistFetchInfo,
        databaseManager: DatabaseManager,
        consecutiveFailures: inout Int
    ) async -> Bool {
        Logger.info("Fetching info for '\(artist.name)' (image: \(artist.wantsImage), bio: \(artist.wantsBio))")
        let outcome = await fetchOutcome(for: artist, databaseManager: databaseManager)
        if Task.isCancelled { return false }

        persistOutcome(outcome, for: artist, databaseManager: databaseManager)
        if outcome.hasNetworkFailure && outcome.imageResult == nil && outcome.bio == nil {
            consecutiveFailures += 1
            return consecutiveFailures >= Self.maxConsecutiveFailures
        }
        markMissingFieldsIfNeeded(outcome, for: artist, databaseManager: databaseManager)
        consecutiveFailures = 0
        return false
    }

    private struct ArtistFetchOutcome {
        let imageResult: ImageResult?
        let bio: String?
        let bioSource: String
        let imageFailed: Bool
        let bioFailed: Bool

        var hasNetworkFailure: Bool { imageFailed || bioFailed }
    }

    private func fetchOutcome(
        for artist: ArtistFetchInfo,
        databaseManager: DatabaseManager
    ) async -> ArtistFetchOutcome {
        var errorsBefore = networkErrors
        let libraryAlbums: @Sendable () -> [String] = {
            databaseManager.getAlbumTitles(artistId: artist.id)
        }
        let apple = await fetchAppleMusicInfo(name: artist.name, libraryAlbums: libraryAlbums)
        let appleFailed = networkErrors != errorsBefore

        // The fallback sources only fill a gap: an artist that already
        // has a photo or bio from them keeps it when Apple Music has none.
        errorsBefore = networkErrors
        var imageResult = artist.wantsImage ? apple?.image : nil
        if artist.wantsImage, imageResult == nil, !artist.hasImage {
            imageResult = await fetchArtistImage(name: artist.name, libraryAlbums: libraryAlbums)
        }
        let imageFailed = appleFailed || networkErrors != errorsBefore

        errorsBefore = networkErrors
        var bio = artist.wantsBio ? apple?.bio : nil
        var bioSource = ArtistInfoSource.appleMusic
        if artist.wantsBio, bio == nil, !artist.hasBio {
            bio = await fetchArtistBio(name: artist.name)
            bioSource = "last.fm"
        }
        let bioFailed = appleFailed || networkErrors != errorsBefore

        return ArtistFetchOutcome(
            imageResult: imageResult,
            bio: bio,
            bioSource: bioSource,
            imageFailed: imageFailed,
            bioFailed: bioFailed
        )
    }

    private func persistOutcome(
        _ outcome: ArtistFetchOutcome,
        for artist: ArtistFetchInfo,
        databaseManager: DatabaseManager
    ) {
        if let imageResult = outcome.imageResult,
           let compressed = ImageUtils.compressImage(
               from: imageResult.imageData,
               source: "ArtistBioManager/\(imageResult.source)"
           ) {
            let source = imageResult.source.components(separatedBy: " – ").first ?? imageResult.source
            databaseManager.updateArtistInfo(
                artistId: artist.id,
                imageData: compressed,
                imageUrl: imageResult.imageUrl,
                imageSource: source,
                bio: outcome.bio,
                bioSource: outcome.bio != nil ? outcome.bioSource : nil
            )
        } else if let bio = outcome.bio {
            databaseManager.updateArtistInfo(artistId: artist.id, bio: bio, bioSource: outcome.bioSource)
        }
    }

    private func markMissingFieldsIfNeeded(
        _ outcome: ArtistFetchOutcome,
        for artist: ArtistFetchInfo,
        databaseManager: DatabaseManager
    ) {
        // A miss = an attempted fetch that got an empty remote response.
        // (A downloaded image that fails local compression is not a miss; it
        // stays unstamped so it retries rather than being skipped.)
        if artist.wantsImage && outcome.imageResult == nil && !outcome.imageFailed {
            databaseManager.markArtistImageFetchFailed(artistId: artist.id)
        }
        if artist.wantsBio && outcome.bio == nil && !outcome.bioFailed {
            databaseManager.markArtistBioFetchFailed(artistId: artist.id)
        }
    }

    /// Search Deezer, MusicBrainz/Wikidata and TMDB for all available artist images (used by image picker sheet)
    func searchAllImages(for artistName: String) async -> [ImageResult] {
        async let deezerResults = searchDeezerImages(name: artistName)
        async let mbResults = searchMusicBrainzImages(name: artistName)
        async let tmdbResults = searchTMDBImages(name: artistName)
        return await deezerResults + mbResults + tmdbResults
    }

    private func fetchArtistImage(name: String, libraryAlbums: @Sendable () -> [String]) async -> ImageResult? {
        if let result = await fetchDeezerImage(name: name, libraryAlbums: libraryAlbums) {
            return result
        }
        if let result = await searchMusicBrainzImages(name: name, limit: 1).first {
            return result
        }
        return await searchTMDBImages(name: name, limit: 1).first
    }
}
