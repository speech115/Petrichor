//
//  ArtistBioCatalogSources.swift
//  Petrichor
//
//  Deezer and Apple Music artist photo/bio lookup helpers for ArtistBioManager.
//

import Foundation

extension ArtistBioManager {
    private enum AppleMusic {
        static let searchURL = "https://itunes.apple.com/search"
        static let lookupURL = "https://itunes.apple.com/lookup"
        static let pageURL = "https://music.apple.com"
        static let storefronts = ["ru", "us"]
        static let searchDelay: TimeInterval = 3.1
        static let pageDelay: TimeInterval = 1.0
    }

    private enum Deezer {
        static let searchURL = "https://api.deezer.com/search/artist"
        static let artistURL = "https://api.deezer.com/artist"
        static let rateLimitDelay: TimeInterval = 0.3
    }

    struct AppleMusicInfo {
        let image: ImageResult?
        let bio: String?
    }

    // MARK: - Deezer

    func fetchDeezerImage(name: String, libraryAlbums: @Sendable () -> [String]) async -> ImageResult? {
        guard var components = URLComponents(string: Deezer.searchURL) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "q", value: name),
            URLQueryItem(name: "limit", value: "10")
        ]
        guard let url = components.url,
              let data = await deezerData(url) else { return nil }

        let candidates = DeezerArtist.candidates(fromSearch: data)
        let named = DeezerArtist.sameName(as: name, in: candidates)
        guard !named.isEmpty else { return nil }

        var albumCache: [Int: [DeezerArtist.Album]] = [:]
        for candidate in named {
            if let albums = await deezerAlbums(artistId: candidate.id) {
                albumCache[candidate.id] = albums
            }
        }

        guard let picked = DeezerArtist.pick(
            name: name,
            candidates: candidates,
            catalogAlbums: { albumCache[$0.id] },
            libraryAlbums: named.count > 1 ? libraryAlbums() : []
        ), let pictureURL = picked.pictureURL,
              let imageData = await downloadImageData(from: pictureURL.absoluteString) else {
            return nil
        }
        return ImageResult(imageData: imageData, imageUrl: pictureURL.absoluteString, source: ArtistInfoSource.deezer)
    }

    func searchDeezerImages(name: String, limit: Int = 6) async -> [ImageResult] {
        guard var components = URLComponents(string: Deezer.searchURL) else { return [] }
        components.queryItems = [
            URLQueryItem(name: "q", value: name),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components.url,
              let data = await deezerData(url) else { return [] }

        var images: [ImageResult] = []
        for candidate in DeezerArtist.candidates(fromSearch: data).prefix(limit) {
            guard let pictureURL = candidate.pictureURL,
                  let imageData = await downloadImageData(from: pictureURL.absoluteString) else { continue }
            let label = "\(ArtistInfoSource.deezer) – \(candidate.name)"
            images.append(ImageResult(imageData: imageData, imageUrl: pictureURL.absoluteString, source: label))
        }
        return images
    }

    private func deezerAlbums(artistId: Int) async -> [DeezerArtist.Album]? {
        guard let url = URL(string: "\(Deezer.artistURL)/\(artistId)/albums?limit=100"),
              let data = await deezerData(url) else { return nil }
        return DeezerArtist.albums(fromResponse: data)
    }

    private func deezerData(_ url: URL) async -> Data? {
        lastDeezerRequest = await waitForRateLimit(lastRequest: lastDeezerRequest, delay: Deezer.rateLimitDelay)
        guard let data = await performGet(url: url, logContext: "Deezer error for '\(url.absoluteString)'") else {
            return nil
        }
        if DeezerArtist.isQuotaError(data) {
            networkErrors += 1
            return nil
        }
        return data
    }

    // MARK: - Apple Music

    /// The artist's Apple Music photo and bio, or nil when the catalog has no
    /// artist that is surely this one. The bio is taken from the first
    /// storefront that has one; the photo is the same in all of them.
    func fetchAppleMusicInfo(name: String, libraryAlbums: @Sendable () -> [String]) async -> AppleMusicInfo? {
        guard let searchHit = await searchAppleMusicCatalog(name: name) else { return nil }

        // Look up albums for every same-named candidate (bounded by limit=10) so
        // artists with 4+ homonyms (e.g. SALUKI, 104) aren't rejected as undecided.
        let named = AppleMusicArtist.sameName(as: name, in: searchHit.candidates)
        var lookups: [Int: [String]] = [:]
        if named.count > 1 {
            for candidate in named {
                lookups[candidate.id] = await catalogAlbums(artistId: candidate.id, storefront: searchHit.storefront)
            }
        }
        guard let artist = AppleMusicArtist.pick(
            name: name,
            candidates: searchHit.candidates,
            catalogAlbums: { lookups[$0.id] },
            libraryAlbums: lookups.isEmpty ? [] : libraryAlbums()
        ) else { return nil }

        return await fetchAppleMusicPageDetails(artistId: artist.id)
    }

    private func searchAppleMusicCatalog(name: String) async -> (candidates: [AppleMusicArtist.Candidate], storefront: String)? {
        for storefront in AppleMusic.storefronts {
            guard var components = URLComponents(string: AppleMusic.searchURL) else { return nil }
            components.queryItems = [
                URLQueryItem(name: "term", value: name),
                URLQueryItem(name: "entity", value: "musicArtist"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "country", value: storefront)
            ]
            guard let searchURL = components.url,
                  let searchData = await appleMusicData(searchURL, isSearch: true) else { continue }
            let found = AppleMusicArtist.candidates(fromSearch: searchData)
            if !AppleMusicArtist.sameName(as: name, in: found).isEmpty {
                return (found, storefront)
            }
        }
        return nil
    }

    private func fetchAppleMusicPageDetails(artistId: Int) async -> AppleMusicInfo {
        var imageURL: URL?
        var bio: String?
        for storefront in AppleMusic.storefronts {
            guard let pageURL = URL(string: "\(AppleMusic.pageURL)/\(storefront)/artist/\(artistId)"),
                  let pageData = await appleMusicData(pageURL, isSearch: false),
                  let html = String(bytes: pageData, encoding: .utf8),
                  let page = AppleMusicArtist.parsePage(html: html) else { continue }
            imageURL = imageURL ?? page.imageURL
            bio = page.bio
            if bio != nil { break }
        }

        var image: ImageResult?
        if let imageURL, let data = await downloadImageData(from: imageURL.absoluteString) {
            image = ImageResult(imageData: data, imageUrl: imageURL.absoluteString, source: ArtistInfoSource.appleMusic)
        }
        return AppleMusicInfo(image: image, bio: bio)
    }

    private func catalogAlbums(artistId: Int, storefront: String = AppleMusic.storefronts[0]) async -> [String] {
        guard var components = URLComponents(string: AppleMusic.lookupURL) else { return [] }
        components.queryItems = [
            URLQueryItem(name: "id", value: String(artistId)),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "200"),
            URLQueryItem(name: "country", value: storefront)
        ]
        guard let url = components.url, let data = await appleMusicData(url, isSearch: true) else { return [] }
        return AppleMusicArtist.albumTitles(fromLookup: data)
    }

    /// The body of a 200 answer, rate-limited per host; nil otherwise. A 404
    /// page (an artist the storefront doesn't carry) is an empty answer.
    private func appleMusicData(_ url: URL, isSearch: Bool) async -> Data? {
        if isSearch {
            lastITunesRequest = await waitForRateLimit(lastRequest: lastITunesRequest, delay: AppleMusic.searchDelay)
        } else {
            lastAppleMusicPageRequest = await waitForRateLimit(
                lastRequest: lastAppleMusicPageRequest,
                delay: AppleMusic.pageDelay
            )
        }
        return await performGet(url: url, logContext: "Apple Music error for '\(url.absoluteString)'")
    }

    // MARK: - Shared HTTP & Rate Limiting Helpers

    func performGet(url: URL, bearerToken: String? = nil, logContext: String) async -> Data? {
        var request = URLRequest(url: url)
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await fetch(request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        } catch {
            if isCancellation(error) { return nil }
            if error is URLError { networkErrors += 1 }
            Logger.error("\(logContext): \(error.localizedDescription)")
            return nil
        }
    }

    /// A cancelled URLSession request throws `URLError.cancelled`, not `CancellationError`,
    /// so the fetch task being restarted/cancelled would otherwise log as an error.
    func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    func downloadImageData(from urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        guard let (data, response) = try? await fetch(URLRequest(url: url)),
              let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              data.count >= Self.minimumImageSize else {
            return nil
        }
        return data
    }

    /// `URLSession` throws only for transport failures. A 429 or 5xx is the
    /// service being unavailable too, not an answer, so it also counts toward
    /// the offline breaker instead of stamping the artist as a miss.
    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (data, response) = try await AppInfo.urlSession.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode,
           ArtistInfoSource.isTransientHTTPStatus(status) {
            networkErrors += 1
        }
        return (data, response)
    }

    /// Same name, ignoring case, accents and character width ("Tyler， The
    /// Creator" from a fullwidth-comma tag is "Tyler, The Creator"). The whole
    /// name, not a substring: "Pilo" must not land on an actor called Kristaq Pilo.
    func isNameMatch(query: String, result: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return query.compare(result, options: options) == .orderedSame
    }

    /// Takes the previous timestamp by value and returns the new one for the
    /// caller to store, rather than `inout`: an actor-isolated stored property
    /// can't be passed `inout` across the `await` inside here (exclusive
    /// access can't span a suspension point), even though nothing else could
    /// actually touch it meanwhile.
    func waitForRateLimit(lastRequest: Date?, delay: TimeInterval) async -> Date {
        if let last = lastRequest {
            let elapsed = Date().timeIntervalSince(last)
            let waitTime = delay - elapsed
            if waitTime > 0 {
                try? await Task.sleep(nanoseconds: UInt64(waitTime * 1_000_000_000))
            }
        }
        return Date()
    }
}
