import Foundation
import Testing
@testable import Petrichor

/// The artist-info services answer with JSON the app does not control. A
/// malformed entry must cost only that entry, and the first-match rules
/// (first header section, first P18 claim) must hold.
struct ArtistInfoResponsesTests {
    private static func data(_ json: String) -> Data { Data(json.utf8) }

    // MARK: - Apple Music

    @Test func iTunesEntryWithWrongTypesIsSkippedNotTheList() {
        let search = Self.data("""
            {"results":[{"wrapperType":"artist","artistName":"Bad","artistId":"x"},
            {"wrapperType":"artist","artistName":"Radiohead","artistId":657515},
            {"wrapperType":"collection","collectionName":7},
            {"wrapperType":"collection","collectionName":"Kid A"}]}
            """)
        #expect(AppleMusicArtist.candidates(fromSearch: search) == [.init(id: 657515, name: "Radiohead")])
        #expect(AppleMusicArtist.albumTitles(fromLookup: search) == ["Kid A"])
    }

    @Test func foreignSectionsOfAnyShapeAreIgnored() {
        let html = """
            <script type="application/json" id="serialized-server-data">\
            {"data":[{"data":{"sections":[{"itemKind":"squareLockup","items":[{"artwork":"x","bio":42}, 7]},\
            {"itemKind":"artistDetailHeader","items":[{"bio":"Hi"}]}]}}]}</script>
            """
        #expect(AppleMusicArtist.parsePage(html: html) == .init(imageURL: nil, bio: "Hi"))
    }

    @Test func theFirstHeaderSectionDecidesEvenWhenEmpty() {
        let html = """
            <script type="application/json" id="serialized-server-data">\
            {"data":[{"data":{"sections":[{"itemKind":"artistDetailHeader","items":[]},\
            {"itemKind":"artistDetailHeader","items":[{"bio":"Hi"}]}]}}]}</script>
            """
        #expect(AppleMusicArtist.parsePage(html: html) == nil)
    }

    // MARK: - Deezer

    @Test func deezerEntryWithWrongTypesIsSkippedNotTheList() {
        let search = Self.data("""
            {"data":[{"id":"x","name":"Bad"},{"id":1,"name":"Good","picture_big":"https://e.dzcdn.net/images/artist/44d9b0ca12109eb52e88be613997e9f0/500x500.jpg"}]}
            """)
        let albums = Self.data(#"{"data":[{"title":5},{"title":"Kept"}]}"#)
        #expect(DeezerArtist.candidates(fromSearch: search).map(\.name) == ["Good"])
        #expect(DeezerArtist.candidates(fromSearch: search).first?.pictureURL != nil)
        #expect(DeezerArtist.albums(fromResponse: albums) == [.init(title: "Kept", coverHash: nil)])
    }

    @Test(arguments: [
        (#"{"error":{"code":4}}"#, true),
        (#"{"error":{"type":"Exception"}}"#, true),
        (#"{"error":{"type":"OAuthException","code":300}}"#, false),
        (#"{"data":[]}"#, false),
        ("not json", false)
    ])
    func deezerQuotaErrors(body: String, isQuota: Bool) {
        #expect(DeezerArtist.isQuotaError(Self.data(body)) == isQuota)
    }

    // MARK: - MusicBrainz / Wikidata

    @Test func musicBrainzArtistsWithoutAnIdAreSkipped() {
        let search = Self.data("""
            {"artists":[{"id":"a-1","name":"Pilo"},{"id":5,"name":"Bad"},{"id":"b-2"}]}
            """)
        #expect(MusicBrainzResponse.artists(fromSearch: search) == [.init(id: "a-1", name: "Pilo"), .init(id: "b-2", name: nil)])
        #expect(MusicBrainzResponse.artists(fromSearch: Self.data("[]")).isEmpty)
    }

    @Test func musicBrainzKeepsOnlyWikidataRelationsInOrder() {
        let lookup = Self.data("""
            {"relations":[{"type":"discogs","url":{"resource":"https://discogs.com/a"}},
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q1"}},
            {"type":"wikidata","url":{"resource":3}},
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q2"}}]}
            """)
        #expect(MusicBrainzResponse.wikidataURLs(fromLookup: lookup) == [
            "https://www.wikidata.org/wiki/Q1", "https://www.wikidata.org/wiki/Q2"
        ])
    }

    @Test func wikidataReadsOnlyTheFirstImageClaim() {
        let claims = Self.data("""
            {"claims":{"P18":[{"mainsnak":{"datavalue":{"value":"Thom Yorke.jpg","type":"string"}}},
            {"mainsnak":{"datavalue":{"value":"Other.jpg"}}}]}}
            """)
        #expect(WikidataResponse.imageFilename(fromClaims: claims) == "Thom Yorke.jpg")
        #expect(WikidataResponse.imageFilename(fromClaims: Self.data(#"{"claims":{}}"#)) == nil)
        #expect(WikidataResponse.imageFilename(fromClaims: Self.data(#"{"claims":{"P18":[]}}"#)) == nil)
    }

    // MARK: - TMDB / Last.fm

    @Test func tmdbKeepsPeopleWithoutAPhotoInSearchOrder() {
        let search = Self.data("""
            {"results":[{"id":1,"name":"Dmitry Kuznetsov","profile_path":"/a.jpg"},{"id":2,"name":"No Photo","profile_path":null}]}
            """)
        #expect(TMDBResponse.people(fromSearch: search) == [
            .init(id: 1, name: "Dmitry Kuznetsov", profilePath: "/a.jpg"),
            .init(id: 2, name: "No Photo", profilePath: nil)
        ])
        #expect(TMDBResponse.aliases(fromPerson: Self.data(#"{"also_known_as":["Хаски"]}"#)) == ["Хаски"])
        #expect(TMDBResponse.aliases(fromPerson: Self.data(#"{"status_code":34}"#)).isEmpty)
    }

    @Test func lastFMBioDropsTheReadMoreLink() {
        let info = Self.data("""
            {"artist":{"bio":{"summary":"Band from Oxford. <a href=\\"https://www.last.fm/music/Radiohead\\">Read more on Last.fm</a>"}}}
            """)
        let linkOnly = Self.data(#"{"artist":{"bio":{"summary":" <a href=\"x\">Read more</a> "}}}"#)
        #expect(LastFMResponse.bio(fromArtistInfo: info) == "Band from Oxford.")
        #expect(LastFMResponse.bio(fromArtistInfo: linkOnly) == nil)
        #expect(LastFMResponse.bio(fromArtistInfo: Self.data(#"{"error":6}"#)) == nil)
    }
}
