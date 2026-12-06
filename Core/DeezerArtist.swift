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

    /// Deezer signals rate-limit / quota exhaustion with HTTP 200 and an
    /// `{"error": {"code": 4, ...}}` body; treat it as a transient failure
    /// rather than an empty search result.
    static func isQuotaError(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else {
            return false
        }
        return (error["code"] as? Int) == 4 || (error["type"] as? String) == "Exception"
    }

    // MARK: - Parsing responses

    static func candidates(fromSearch data: Data) -> [Candidate] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard let id = item["id"] as? Int,
                  let name = item["name"] as? String else { return nil }
            let rawURL = (item["picture_xl"] as? String) ?? (item["picture_big"] as? String)
            let url = rawURL.flatMap(URL.init(string:)).flatMap { imageHash(from: $0) != nil ? $0 : nil }
            return Candidate(id: id, name: name, pictureURL: url)
        }
    }

    static func albums(fromResponse data: Data) -> [Album] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard let title = item["title"] as? String else { return nil }
            let rawCover = (item["cover_xl"] as? String) ?? (item["cover_big"] as? String)
            let coverHash = rawCover.flatMap(URL.init(string:)).flatMap(imageHash(from:))
            return Album(title: title, coverHash: coverHash)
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
