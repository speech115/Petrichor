//
// AppleMusicArtist
//
// Pure parsing for the Apple Music artist source: picking the catalog artist
// that is the library's artist, and reading the photo and the bio out of the
// public artist page (music.apple.com), which carries them in its
// `serialized-server-data` JSON. No network here; ArtistBioManager fetches.
//

import Foundation

/// The `image_source` / `bio_source` value of what came from Apple Music.
enum ArtistInfoSource {
    static let appleMusic = "applemusic"
    static let deezer = "deezer"
    /// When Apple Music became the source. A row stamped earlier was filled
    /// from the old sources and is due for an Apple Music attempt.
    static let appleMusicSince = Date(timeIntervalSince1970: 1_795_780_800) // 2026-11-27 12:00 UTC
    /// When Deezer portrait fallback and multi-homonym Apple Music lookup
    /// arrived. Rows still lacking any photo (`image_source IS NULL`) and
    /// stamped earlier become due once so existing libraries backfill them.
    static let deezerSince = Date(timeIntervalSince1970: 1_796_569_200) // 2026-12-06 15:00 UTC

    /// HTTP statuses that mean the remote service throttled or failed
    /// temporarily (iTunes Search returns 403 as well as 429 on rate limits),
    /// rather than answering "not found".
    static func isTransientHTTPStatus(_ status: Int) -> Bool {
        status == 403 || status == 429 || status >= 500
    }

    /// Whether a fetch run may start. Runs are spaced by `interval`, but the
    /// first one after Apple Music arrived starts at once instead of waiting
    /// out a run of the old sources.
    static func isRunDue(lastStart: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastStart, lastStart >= appleMusicSince else { return true }
        return now.timeIntervalSince(lastStart) >= interval
    }
}

enum AppleMusicArtist {
    struct Candidate: Equatable {
        let id: Int
        let name: String
    }

    struct Page: Equatable {
        /// The artist's own photo. An artist without one has no `artwork` in
        /// the header, only `fallbackArtwork` (an album cover), which is not
        /// a photo of them and is left out.
        let imageURL: URL?
        /// Plain text, paragraphs separated by a blank line.
        let bio: String?
    }

    /// Side of the requested photo; the page serves any size from a template.
    static let imageSide = 1000

    // MARK: - Choosing the artist

    /// The candidates named exactly like the library artist, ignoring case,
    /// accents and character width, in search order.
    static func sameName(as name: String, in candidates: [Candidate]) -> [Candidate] {
        candidates.filter { isSameName(name, $0.name) }
    }

    /// The library artist's catalog id, or nil when that can't be told.
    /// One same-named candidate is taken. Several ("RAM", "Decades") are told
    /// apart by the albums: the one whose catalog has an album the library
    /// has wins, and when none or more than one does, nothing is taken, since
    /// someone else's face is worse than initials. `catalogAlbums` is nil for
    /// a candidate whose albums were not looked up; it could own the album
    /// too, so it also leaves the pick undecided.
    static func pick(
        name: String,
        candidates: [Candidate],
        catalogAlbums: (Candidate) -> [String]?,
        libraryAlbums: [String]
    ) -> Candidate? {
        let named = sameName(as: name, in: candidates)
        if named.count <= 1 { return named.first }
        let catalogs = named.map(catalogAlbums)
        guard !catalogs.contains(where: { $0 == nil }) else { return nil }
        let confirmed = zip(named, catalogs).filter { sharesAlbum($0.1 ?? [], libraryAlbums) }
        return confirmed.count == 1 ? confirmed[0].0 : nil
    }

    /// True when a catalog album and a library album are the same record.
    /// The catalog suffixes singles and EPs (" - Single") and the library
    /// often drops or adds edition notes, so titles are compared without them.
    static func sharesAlbum(_ catalog: [String], _ library: [String]) -> Bool {
        let libraryKeys = Set(library.map(albumKey).filter { !$0.isEmpty })
        return catalog.contains { libraryKeys.contains(albumKey($0)) }
    }

    static func albumKey(_ title: String) -> String {
        var key = title
        for suffix in [" - Single", " - EP"] where key.hasSuffix(suffix) {
            key.removeLast(suffix.count)
        }
        // "Blonde (Deluxe Edition)" and "Blonde [Explicit]" are "Blonde".
        key = key.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        return key.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    // MARK: - Search results

    private struct SearchResponse: Decodable {
        let results: [LossyElement<ResultEntry>]?
    }

    private struct ResultEntry: Decodable {
        let wrapperType: String
        let artistId: Int?
        let artistName: String?
        let collectionName: String?
    }

    private struct HeaderItem: Decodable {
        let artwork: HeaderArtwork?
        let bio: String?
    }

    private struct HeaderArtwork: Decodable {
        let dictionary: HeaderArtworkDictionary?
    }

    private struct HeaderArtworkDictionary: Decodable {
        let url: String?
    }

    private struct ServerDataSection: Decodable {
        let itemKind: String?
        let items: [LossyElement<HeaderItem>]?
    }

    private struct ServerDataPageBody: Decodable {
        let sections: [LossyElement<ServerDataSection>]?
    }

    private struct ServerDataPageWrapper: Decodable {
        let data: ServerDataPageBody?
    }

    private struct ServerDataPayload: Decodable {
        let data: [LossyElement<ServerDataPageWrapper>]?
    }

    /// Artists from an iTunes Search `entity=musicArtist` response.
    static func candidates(fromSearch data: Data) -> [Candidate] {
        results(in: data).compactMap { result in
            guard result.wrapperType == "artist",
                  let id = result.artistId,
                  let name = result.artistName else { return nil }
            return Candidate(id: id, name: name)
        }
    }

    /// Album titles from an iTunes `lookup?entity=album` response.
    static func albumTitles(fromLookup data: Data) -> [String] {
        results(in: data).compactMap { result in
            guard result.wrapperType == "collection" else { return nil }
            return result.collectionName
        }
    }

    private static func results(in data: Data) -> [ResultEntry] {
        let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data)
        return (decoded?.results ?? []).compactMap(\.value)
    }

    // MARK: - Artist page

    /// Photo and bio from an artist page, or nil when the page has no artist
    /// header (a 404 page, a changed layout).
    static func parsePage(html: String) -> Page? {
        guard let header = artistHeader(in: html) else { return nil }
        let template = header.artwork?.dictionary?.url
        let bio = header.bio.map(plainText).flatMap { $0.isEmpty ? nil : $0 }
        return Page(imageURL: template.flatMap { imageURL(template: $0, side: imageSide) }, bio: bio)
    }

    /// "…/{w}x{h}{c}.{f}" → "…/1000x1000bb.jpg".
    static func imageURL(template: String, side: Int) -> URL? {
        URL(string: template
            .replacingOccurrences(of: "{w}", with: String(side))
            .replacingOccurrences(of: "{h}", with: String(side))
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: "jpg"))
    }

    /// The bio comes as light HTML (`<i>` for titles, `<br>` now and then).
    static func plainText(_ html: String) -> String {
        html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func artistHeader(in html: String) -> HeaderItem? {
        guard let open = html.range(of: #"id="serialized-server-data">"#),
              let close = html.range(of: "</script>", range: open.upperBound..<html.endIndex),
              let payload = try? JSONDecoder().decode(
                ServerDataPayload.self,
                from: Data(html[open.upperBound..<close.lowerBound].utf8)
              ) else { return nil }
        for page in payload.data ?? [] {
            for sectionWrapper in page.value?.data?.sections ?? [] {
                guard let section = sectionWrapper.value,
                      section.itemKind == "artistDetailHeader" else { continue }
                return section.items?.first?.value
            }
        }
        return nil
    }
}
