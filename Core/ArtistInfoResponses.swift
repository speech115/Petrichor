//
// ArtistInfoResponses
//
// Typed Decodable parsing of the MusicBrainz, Wikidata, TMDB and Last.fm answers
// that ArtistBioManager fetches. No network here.
//

import Foundation

private struct MusicBrainzSearchPayload: Decodable {
    let artists: [LossyElement<Entry>]?
    struct Entry: Decodable {
        let id: String
        let name: String?
    }
}

private struct MusicBrainzLookupPayload: Decodable {
    let relations: [LossyElement<Relation>]?
    struct Relation: Decodable {
        let type: String?
        let url: URLInfo?
    }
    struct URLInfo: Decodable {
        let resource: String
    }
}

private struct WikidataClaimsPayload: Decodable {
    let claims: Claims?
    struct Claims: Decodable {
        let p18: [LossyElement<Claim>]?
        private enum CodingKeys: String, CodingKey { case p18 = "P18" }
    }
    struct Claim: Decodable {
        let mainsnak: Mainsnak?
    }
    struct Mainsnak: Decodable {
        let datavalue: DataValue?
    }
    struct DataValue: Decodable {
        let value: String?
    }
}

private struct TMDBSearchPayload: Decodable {
    let results: [LossyElement<Entry>]?
    struct Entry: Decodable {
        let id: Int?
        let name: String?
        let profilePath: String?

        private enum CodingKeys: String, CodingKey {
            case id, name
            case profilePath = "profile_path"
        }
    }
}

private struct TMDBPersonPayload: Decodable {
    let alsoKnownAs: [LossyElement<String>]?
    private enum CodingKeys: String, CodingKey { case alsoKnownAs = "also_known_as" }
}

private struct LastFMArtistInfoPayload: Decodable {
    let artist: Artist?
    struct Artist: Decodable {
        let bio: Bio?
    }
    struct Bio: Decodable {
        let summary: String?
    }
}

enum MusicBrainzResponse {
    struct Artist: Equatable {
        let id: String
        let name: String?
    }

    /// Artists from a `/ws/2/artist/?query=` search.
    static func artists(fromSearch data: Data) -> [Artist] {
        guard let payload = try? JSONDecoder().decode(MusicBrainzSearchPayload.self, from: data) else { return [] }
        return (payload.artists ?? []).compactMap { entry in
            entry.value.map { Artist(id: $0.id, name: $0.name) }
        }
    }

    /// Wikidata URLs from an artist lookup with `inc=url-rels`, in order.
    static func wikidataURLs(fromLookup data: Data) -> [String] {
        guard let payload = try? JSONDecoder().decode(MusicBrainzLookupPayload.self, from: data) else { return [] }
        return (payload.relations ?? []).compactMap { relation in
            guard let item = relation.value, item.type == "wikidata" else { return nil }
            return item.url?.resource
        }
    }
}

enum WikidataResponse {
    /// The Commons file name of the first P18 (image) claim.
    static func imageFilename(fromClaims data: Data) -> String? {
        guard let payload = try? JSONDecoder().decode(WikidataClaimsPayload.self, from: data) else { return nil }
        return payload.claims?.p18?.first?.value?.mainsnak?.datavalue?.value
    }
}

enum TMDBResponse {
    struct Person: Equatable {
        let id: Int?
        let name: String?
        let profilePath: String?
    }

    /// People from `/3/search/person`, in search order, with or without a photo.
    static func people(fromSearch data: Data) -> [Person] {
        guard let payload = try? JSONDecoder().decode(TMDBSearchPayload.self, from: data) else { return [] }
        return (payload.results ?? []).compactMap { entry in
            entry.value.map { Person(id: $0.id, name: $0.name, profilePath: $0.profilePath) }
        }
    }

    /// `also_known_as` from `/3/person/{id}`.
    static func aliases(fromPerson data: Data) -> [String] {
        guard let payload = try? JSONDecoder().decode(TMDBPersonPayload.self, from: data) else { return [] }
        return (payload.alsoKnownAs ?? []).compactMap(\.value)
    }
}

enum LastFMResponse {
    /// The bio summary of `artist.getinfo` without the "Read more" link, or
    /// nil when there is none.
    static func bio(fromArtistInfo data: Data) -> String? {
        guard let payload = try? JSONDecoder().decode(LastFMArtistInfoPayload.self, from: data),
              let content = payload.artist?.bio?.summary else { return nil }
        let cleaned = content
            .replacingOccurrences(of: "<a href=\".*?\">.*?</a>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
