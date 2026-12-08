//
//  ArtistBioReferenceSources.swift
//  Petrichor
//
//  MusicBrainz/Wikidata, TMDB, and Last.fm fallback fetchers for ArtistBioManager.
//

import CryptoKit
import Foundation

extension ArtistBioManager {
    private enum MusicBrainz {
        static let searchURL = "https://musicbrainz.org/ws/2/artist/"
        static let rateLimitDelay: TimeInterval = 1.1 // 1 req/sec with margin
    }

    private enum Wikidata {
        static let apiURL = "https://www.wikidata.org/w/api.php"
        static let rateLimitDelay: TimeInterval = 0.5
    }

    private enum TMDB {
        static let searchURL = "https://api.themoviedb.org/3/search/person"
        static let personURL = "https://api.themoviedb.org/3/person"
        static let imageBaseURL = "https://image.tmdb.org/t/p/w500"
        static let rateLimitDelay: TimeInterval = 0.3 // ~40 req / 10s
    }

    private enum LastFM {
        static let apiBaseURL = "https://ws.audioscrobbler.com/2.0/"
        static let rateLimitDelay: TimeInterval = 0.25
    }

    // MARK: - MusicBrainz / Wikidata Search

    func searchMusicBrainzImages(name: String, limit: Int = 6) async -> [ImageResult] {
        lastMusicBrainzRequest = await waitForRateLimit(lastRequest: lastMusicBrainzRequest, delay: MusicBrainz.rateLimitDelay)

        guard var components = URLComponents(string: MusicBrainz.searchURL) else { return [] }
        components.queryItems = [
            URLQueryItem(name: "query", value: "artist:\"\(name)\""),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components.url,
              let data = await performGet(url: url, logContext: "MusicBrainz error for '\(name)'") else {
            return []
        }

        var images: [ImageResult] = []
        for artist in MusicBrainzResponse.artists(fromSearch: data).prefix(limit) {
            if limit == 1, let resultName = artist.name, !isNameMatch(query: name, result: resultName) {
                continue
            }
            if let imageResult = await resolveImageViaMusicBrainz(mbid: artist.id, artistName: artist.name, limit: limit) {
                images.append(imageResult)
            }
        }
        return images
    }

    /// Fetch artist relationships from MusicBrainz to find Wikidata URL, then resolve image
    private func resolveImageViaMusicBrainz(mbid: String, artistName: String?, limit: Int) async -> ImageResult? {
        lastMusicBrainzRequest = await waitForRateLimit(lastRequest: lastMusicBrainzRequest, delay: MusicBrainz.rateLimitDelay)

        guard let lookupURL = URL(string: "\(MusicBrainz.searchURL)\(mbid)?inc=url-rels&fmt=json"),
              let data = await performGet(url: lookupURL, logContext: "MusicBrainz lookup error for MBID '\(mbid)'") else {
            return nil
        }

        for resource in MusicBrainzResponse.wikidataURLs(fromLookup: data) {
            if let imageResult = await resolveWikidataImage(wikidataUrl: resource, artistName: artistName, limit: limit) {
                return imageResult
            }
        }
        return nil
    }

    /// Fetch P18 (image) property from Wikidata, then get a direct thumb URL from Commons API
    private func resolveWikidataImage(wikidataUrl: String, artistName: String?, limit: Int) async -> ImageResult? {
        // Extract QID from URL like "https://www.wikidata.org/wiki/Q2831"
        guard let qid = wikidataUrl.split(separator: "/").last.map(String.init) else { return nil }

        lastWikimediaRequest = await waitForRateLimit(lastRequest: lastWikimediaRequest, delay: Wikidata.rateLimitDelay)

        guard var components = URLComponents(string: Wikidata.apiURL) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "action", value: "wbgetclaims"),
            URLQueryItem(name: "entity", value: qid),
            URLQueryItem(name: "property", value: "P18"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url,
              let data = await performGet(url: url, logContext: "Wikidata error for '\(qid)'"),
              let filename = WikidataResponse.imageFilename(fromClaims: data) else {
            return nil
        }

        let imageUrl = commonsThumbUrl(filename: filename, width: 500)
        guard let imageData = await downloadImageData(from: imageUrl) else { return nil }
        let label = limit == 1 ? "musicbrainz" : artistName.map { "musicbrainz – \($0)" } ?? "musicbrainz"
        return ImageResult(imageData: imageData, imageUrl: imageUrl, source: label)
    }

    /// Construct a direct Wikimedia Commons thumbnail URL from a filename.
    /// Uses the MD5-based path scheme: upload.wikimedia.org/wikipedia/commons/thumb/{a}/{ab}/{filename}/{width}px-{filename}
    private func commonsThumbUrl(filename: String, width: Int) -> String {
        let normalized = filename.replacingOccurrences(of: " ", with: "_")
        let md5 = md5Hash(normalized)
        let a = String(md5.prefix(1))
        let ab = String(md5.prefix(2))
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        return "https://upload.wikimedia.org/wikipedia/commons/thumb/\(a)/\(ab)/\(encoded)/\(width)px-\(encoded)"
    }

    private func md5Hash(_ string: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - TMDB Search

    func searchTMDBImages(name: String, limit: Int = 6) async -> [ImageResult] {
        guard let token = tmdbReadAccessToken, !token.isEmpty else { return [] }

        if limit == 1 {
            lastTMDBRequest = await waitForRateLimit(lastRequest: lastTMDBRequest, delay: TMDB.rateLimitDelay)
        }

        guard var components = URLComponents(string: TMDB.searchURL) else { return [] }
        components.queryItems = [URLQueryItem(name: "query", value: name)]
        guard let url = components.url,
              let data = await performGet(url: url, bearerToken: token, logContext: "TMDB error for '\(name)'") else {
            return []
        }

        return await collectTMDBImages(
            people: TMDBResponse.people(fromSearch: data),
            name: name,
            limit: limit,
            token: token
        )
    }

    private func collectTMDBImages(
        people: [TMDBResponse.Person],
        name: String,
        limit: Int,
        token: String
    ) async -> [ImageResult] {
        var images: [ImageResult] = []
        // Auto-fetch looks past the first hit: TMDB also matches aliases, so the
        // artist can sit under a real name (Хаски -> Dmitry Kuznetsov) further down.
        for result in people.prefix(limit == 1 ? 3 : limit) {
            guard let profilePath = result.profilePath,
                  await matchesTMDBPerson(result, queryName: name, limit: limit, token: token) else {
                continue
            }

            let imageUrlString = TMDB.imageBaseURL + profilePath
            if let imageData = await downloadImageData(from: imageUrlString) {
                let label = limit == 1 ? "tmdb" : result.name.map { "tmdb – \($0)" } ?? "tmdb"
                images.append(ImageResult(imageData: imageData, imageUrl: imageUrlString, source: label))
                if limit == 1 { break }
            }
        }
        return images
    }

    private func matchesTMDBPerson(
        _ person: TMDBResponse.Person,
        queryName: String,
        limit: Int,
        token: String
    ) async -> Bool {
        guard limit == 1, !isNameMatch(query: queryName, result: person.name ?? "") else {
            return true
        }
        guard let personId = person.id else { return false }
        return await tmdbAliases(personId: personId, token: token).contains {
            isNameMatch(query: queryName, result: $0)
        }
    }

    private func tmdbAliases(personId: Int, token: String) async -> [String] {
        lastTMDBRequest = await waitForRateLimit(lastRequest: lastTMDBRequest, delay: TMDB.rateLimitDelay)
        guard let url = URL(string: "\(TMDB.personURL)/\(personId)"),
              let data = await performGet(url: url, bearerToken: token, logContext: "TMDB aliases error for \(personId)") else {
            return []
        }
        return TMDBResponse.aliases(fromPerson: data)
    }

    // MARK: - Last.fm Bio

    func fetchArtistBio(name: String) async -> String? {
        guard let apiKey = lastfmApiKey, !apiKey.isEmpty else { return nil }

        lastLastFMRequest = await waitForRateLimit(lastRequest: lastLastFMRequest, delay: LastFM.rateLimitDelay)

        guard var components = URLComponents(string: LastFM.apiBaseURL) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "method", value: "artist.getinfo"),
            URLQueryItem(name: "artist", value: name),
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url,
              let data = await performGet(url: url, logContext: "Last.fm bio error for '\(name)'") else {
            return nil
        }
        return LastFMResponse.bio(fromArtistInfo: data)
    }
}
