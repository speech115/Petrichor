//
// DeezerArtist
//
// Pure parsing and selection for the Deezer artist photo fallback: picking the
// catalog artist that matches the library's artist, filtering placeholder
// silhouettes, and rejecting album-cover fallbacks (where Deezer serves an
// album cover hash as the artist's picture). No network here; ArtistBioManager
// fetches.
//

import Foundation

enum DeezerArtist {
    struct Candidate: Equatable {
        let id: Int
        let name: String
        let pictureURL: URL?
    }

    struct Album: Equatable {
        let title: String
        let coverHash: String?
    }

    /// MD5 of empty string, which Deezer uses on default silhouette URLs.
    private static let emptyHash = "d41d8cd98f00b204e9800998ecf8427e"

    // MARK: - Choosing the artist

    static func sameName(as name: String, in candidates: [Candidate]) -> [Candidate] {
        candidates.filter {
            name.compare($0.name, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        }
    }

    /// Picks the unique matching candidate with a real artist portrait (not a
    /// placeholder and not an album cover fallback).
    static func pick(
        name: String,
        candidates: [Candidate],
        catalogAlbums: (Candidate) -> [Album]?,
        libraryAlbums: [String]
    ) -> Candidate? {
        let named = sameName(as: name, in: candidates)
        guard !named.isEmpty else { return nil }

        let chosen: Candidate
        if named.count == 1 {
            chosen = named[0]
        } else {
            let catalogs = named.map(catalogAlbums)
            guard !catalogs.contains(where: { $0 == nil }) else { return nil }
            let confirmed = zip(named, catalogs).filter { pair in
                let titles = (pair.1 ?? []).map(\.title)
                return AppleMusicArtist.sharesAlbum(titles, libraryAlbums)
            }
            guard confirmed.count == 1 else { return nil }
            chosen = confirmed[0].0
        }

        guard let pictureURL = chosen.pictureURL,
              let pictureHash = imageHash(from: pictureURL),
              let albums = catalogAlbums(chosen) else {
            return nil
        }

        let coverHashes = Set(albums.compactMap(\.coverHash))
        guard !coverHashes.contains(pictureHash) else { return nil }
        return chosen
    }

    private struct QuotaErrorBody: Decodable {
        let code: Int?
        let type: String?
    }

    private struct QuotaResponse: Decodable {
        let error: QuotaErrorBody?
    }

    private struct RawCandidate: Decodable {
        let id: Int
        let name: String
        let pictureXL: String?
        let pictureBig: String?

        private enum CodingKeys: String, CodingKey {
            case id, name
            case pictureXL = "picture_xl"
            case pictureBig = "picture_big"
        }
    }

    private struct SearchResponse: Decodable {
        let data: [LossyElement<RawCandidate>]?
    }

    private struct RawAlbum: Decodable {
        let title: String
        let coverXL: String?
        let coverBig: String?

        private enum CodingKeys: String, CodingKey {
            case title
            case coverXL = "cover_xl"
            case coverBig = "cover_big"
        }
    }

    private struct AlbumsResponse: Decodable {
        let data: [LossyElement<RawAlbum>]?
    }

    /// Deezer signals rate-limit / quota exhaustion with HTTP 200 and an
    /// `{"error": {"code": 4, ...}}` body; treat it as a transient failure
    /// rather than an empty search result.
    static func isQuotaError(_ data: Data) -> Bool {
        guard let payload = try? JSONDecoder().decode(QuotaResponse.self, from: data),
              let error = payload.error else {
            return false
        }
        return error.code == 4 || error.type == "Exception"
    }

    // MARK: - Parsing responses

    static func candidates(fromSearch data: Data) -> [Candidate] {
        guard let payload = try? JSONDecoder().decode(SearchResponse.self, from: data) else {
            return []
        }
        return (payload.data ?? []).compactMap { entry in
            guard let item = entry.value else { return nil }
            let rawURL = item.pictureXL ?? item.pictureBig
            let url = rawURL.flatMap(URL.init(string:)).flatMap { imageHash(from: $0) != nil ? $0 : nil }
            return Candidate(id: item.id, name: item.name, pictureURL: url)
        }
    }

    static func albums(fromResponse data: Data) -> [Album] {
        guard let payload = try? JSONDecoder().decode(AlbumsResponse.self, from: data) else {
            return []
        }
        return (payload.data ?? []).compactMap { entry in
            guard let item = entry.value else { return nil }
            let rawCover = item.coverXL ?? item.coverBig
            let coverHash = rawCover.flatMap(URL.init(string:)).flatMap(imageHash(from:))
            return Album(title: item.title, coverHash: coverHash)
        }
    }

    /// Extracts the 32-char lowercase hex hash from a Deezer CDN URL like
    /// `.../images/artist/<md5>/1000x1000-000000-80-0-0.jpg`, returning `nil`
    /// for empty or default silhouette hashes.
    static func imageHash(from url: URL) -> String? {
        let parts = url.pathComponents
        guard let imagesIdx = parts.firstIndex(of: "images"),
              imagesIdx + 2 < parts.count else {
            return nil
        }
        let candidate = parts[imagesIdx + 2].lowercased()
        guard candidate.count == 32,
              candidate != emptyHash,
              candidate.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return candidate
    }
}
