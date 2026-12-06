import Foundation
import Testing
@testable import Petrichor

/// `DeezerArtist` fills in artist photos when Apple Music has no portrait
/// (only an album cover fallback), while keeping the same strict guarantees:
/// exact name match, album disambiguation for homonyms, and rejecting album
/// cover fallbacks and placeholder silhouettes.
struct DeezerArtistTests {
    private typealias Candidate = DeezerArtist.Candidate
    private typealias Album = DeezerArtist.Album

    @Test func parsesCandidatesAndRejectsPlaceholders() {
        let search = Data("""
            {"data":[
              {"id":10520799,"name":"SALUKI","picture_xl":"https://cdn-images.dzcdn.net/images/artist/da657e6b5b81d3f7172b2f3738eb6cc7/1000x1000-000000-80-0-0.jpg"},
              {"id":2,"name":"NoPhoto","picture_xl":"https://cdn-images.dzcdn.net/images/artist//1000x1000-000000-80-0-0.jpg"},
              {"id":3,"name":"EmptyMD5","picture_xl":"https://cdn-images.dzcdn.net/images/artist/d41d8cd98f00b204e9800998ecf8427e/1000x1000-000000-80-0-0.jpg"}
            ]}
            """.utf8)

        let parsed = DeezerArtist.candidates(fromSearch: search)
        #expect(parsed.count == 3)
        #expect(parsed[0].pictureURL?.absoluteString.contains("da657e6b5b81d3f7172b2f3738eb6cc7") == true)
        #expect(parsed[1].pictureURL == nil)
        #expect(parsed[2].pictureURL == nil)
    }

    @Test func parsesAlbumTitlesAndCoverHashes() {
        let payload = Data("""
            {"data":[
              {"title":"MILITANTUM","cover_xl":"https://cdn-images.dzcdn.net/images/cover/44d9b0ca12109eb52e88be613997e9f0/1000x1000-000000-80-0-0.jpg"},
              {"title":"мрачные треды","cover_xl":"https://cdn-images.dzcdn.net/images/cover/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/1000x1000-000000-80-0-0.jpg"}
            ]}
            """.utf8)

        let albums = DeezerArtist.albums(fromResponse: payload)
        #expect(albums == [
            Album(title: "MILITANTUM", coverHash: "44d9b0ca12109eb52e88be613997e9f0"),
            Album(title: "мрачные треды", coverHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        ])
    }

    @Test func rejectsArtistPhotoWhenHashMatchesAnAlbumCover() {
        let fallbackURL = URL(string: "https://cdn-images.dzcdn.net/images/artist/44d9b0ca12109eb52e88be613997e9f0/1000x1000-000000-80-0-0.jpg")
        let candidate = Candidate(id: 290803481, name: "тёмный принц", pictureURL: fallbackURL)
        let albums = [Album(title: "MILITANTUM", coverHash: "44d9b0ca12109eb52e88be613997e9f0")]

        let picked = DeezerArtist.pick(
            name: "тёмный принц",
            candidates: [candidate],
            catalogAlbums: { _ in albums },
            libraryAlbums: ["MILITANTUM"]
        )

        #expect(picked == nil)
    }

    @Test func acceptsPortraitWhenHashDiffersFromAlbumCovers() {
        let portraitURL = URL(string: "https://cdn-images.dzcdn.net/images/artist/cb8aca99d2991f7742b3b59c5481eb3f/1000x1000-000000-80-0-0.jpg")
        let candidate = Candidate(id: 4646847, name: "Simon Viklund", pictureURL: portraitURL)
        let albums = [Album(title: "Payday 2 (Official Soundtrack, Vol. 2)", coverHash: "11111111111111111111111111111111")]

        let picked = DeezerArtist.pick(
            name: "Simon Viklund",
            candidates: [candidate],
            catalogAlbums: { _ in albums },
            libraryAlbums: ["Payday 2 (Official Soundtrack, Vol. 2)"]
        )

        #expect(picked == candidate)
    }

    @Test func disambiguatesFourOrMoreHomonymsBySharedAlbum() {
        let urlA = URL(string: "https://cdn-images.dzcdn.net/images/artist/da657e6b5b81d3f7172b2f3738eb6cc7/1000x1000-000000-80-0-0.jpg")
        let urlB = URL(string: "https://cdn-images.dzcdn.net/images/artist/56d3e67b12dd05473945bd130fa21161/1000x1000-000000-80-0-0.jpg")
        let candidates = [
            Candidate(id: 1, name: "SALUKI", pictureURL: urlA),
            Candidate(id: 2, name: "SALUKI", pictureURL: urlB),
            Candidate(id: 3, name: "Saluki", pictureURL: urlB),
            Candidate(id: 4, name: "SALUKI", pictureURL: urlB)
        ]
        let catalogs: [Int: [Album]] = [
            1: [Album(title: "Властелин Калек", coverHash: "11111111111111111111111111111111")],
            2: [Album(title: "Other Record", coverHash: "22222222222222222222222222222222")],
            3: [Album(title: "Unrelated", coverHash: "33333333333333333333333333333333")],
            4: []
        ]

        let picked = DeezerArtist.pick(
            name: "SALUKI",
            candidates: candidates,
            catalogAlbums: { catalogs[$0.id] },
            libraryAlbums: ["Властелин Калек", "СТЫД ИЛИ СЛАВА"]
        )

        #expect(picked == candidates[0])
    }

    @Test(arguments: FuzzText.seeds(100))
    func pickNeverReturnsPlaceholderOrAlbumCoverFallback(seed: UInt64) {
        var rng = SeededGenerator(seed: seed)
        let names = ["SALUKI", "saluki", "104", "Simon Viklund", "Other"]
        let target = names.randomElement(using: &rng) ?? "SALUKI"
        let hashes = [
            "da657e6b5b81d3f7172b2f3738eb6cc7",
            "44d9b0ca12109eb52e88be613997e9f0",
            "cb8aca99d2991f7742b3b59c5481eb3f"
        ]
        let candidates: [Candidate] = (0..<Int.random(in: 0...5, using: &rng)).map { idx in
            let hash = hashes.randomElement(using: &rng) ?? hashes[0]
            let url = Bool.random(using: &rng)
                ? URL(string: "https://cdn-images.dzcdn.net/images/artist/\(hash)/1000x1000-000000-80-0-0.jpg")
                : nil
            return Candidate(id: idx, name: names.randomElement(using: &rng) ?? "Other", pictureURL: url)
        }
        let albumsById: [Int: [Album]] = Dictionary(uniqueKeysWithValues: candidates.map { cand in
            let title = Bool.random(using: &rng) ? "Shared Album" : "Different"
            let hash = hashes.randomElement(using: &rng) ?? hashes[0]
            return (cand.id, [Album(title: title, coverHash: hash)])
        })

        guard let picked = DeezerArtist.pick(
            name: target,
            candidates: candidates,
            catalogAlbums: { albumsById[$0.id] },
            libraryAlbums: ["Shared Album"]
        ) else { return }

        #expect(DeezerArtist.sameName(as: target, in: candidates).contains(picked))
        let pickedHash = picked.pictureURL.flatMap(DeezerArtist.imageHash(from:))
        #expect(pickedHash != nil)
        let coverHashes = Set((albumsById[picked.id] ?? []).compactMap(\.coverHash))
        #expect(!coverHashes.contains(pickedHash ?? ""))
    }

    @Test func detectsDeezerHTTP200QuotaErrors() {
        let quota = Data(#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.utf8)
        let ok = Data(#"{"data":[]}"#.utf8)
        #expect(DeezerArtist.isQuotaError(quota))
        #expect(!DeezerArtist.isQuotaError(ok))
    }

    @Test func transientHTTPStatusesInclude403RateLimit() {
        #expect(ArtistInfoSource.isTransientHTTPStatus(403))
        #expect(ArtistInfoSource.isTransientHTTPStatus(429))
        #expect(ArtistInfoSource.isTransientHTTPStatus(500))
        #expect(ArtistInfoSource.isTransientHTTPStatus(503))
        #expect(!ArtistInfoSource.isTransientHTTPStatus(200))
        #expect(!ArtistInfoSource.isTransientHTTPStatus(404))
    }
}
