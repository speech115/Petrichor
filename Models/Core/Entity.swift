import Foundation
import SwiftUI
import CryptoKit

// MARK: - Artist Initials

extension String {
    /// Letters only: "(OST APB) Audio Bullys" gave "(B".
    var artistInitials: String {
        let letters = split(separator: " ").compactMap { $0.first(where: \.isLetter) }
        guard let first = letters.first else { return String(prefix(1)).uppercased() }
        let last = letters.count >= 2 ? letters[letters.count - 1] : nil
        return "\(first)\(last.map(String.init) ?? "")".uppercased()
    }
}

private enum EntityNamespaces {
    static let artist = makeNamespace("6BA7B810-9DAD-11D1-80B4-00C04FD430C8")
    static let album = makeNamespace("6BA7B811-9DAD-11D1-80B4-00C04FD430C8")
    static let category = makeNamespace("6BA7B812-9DAD-11D1-80B4-00C04FD430C8")

    private static func makeNamespace(_ string: String) -> UUID {
        guard let uuid = UUID(uuidString: string) else {
            preconditionFailure("Invalid entity namespace UUID")
        }
        return uuid
    }
}

// MARK: - Library Entity

/// An album or artist page, tile or destination.
enum LibraryEntity: Identifiable {
    case artist(ArtistEntity)
    case album(AlbumEntity)

    var id: UUID {
        switch self {
        case .artist(let artist): artist.id
        case .album(let album): album.id
        }
    }

    var name: String {
        switch self {
        case .artist(let artist): artist.name
        case .album(let album): album.name
        }
    }

    var displayName: String {
        switch self {
        case .artist(let artist): artist.displayName
        case .album(let album): album.displayName
        }
    }

    var isArtist: Bool {
        if case .artist = self { true } else { false }
    }
}

// MARK: - Artist Entity
struct ArtistEntity: Identifiable {
    let id: UUID
    let name: String
    let trackCount: Int
    let artworkData: Data?
    let artworkThumbnail: Data?

    /// Localizes the stored English "Unknown X" sentinel; `name` stays raw for identity and sorting.
    var displayName: String { LibraryFilterType.artists.localizedDisplay(name) }

    /// The thumbnail when the entity cache carried it, the full-size artwork otherwise.
    var displayArtwork: Data? { artworkThumbnail ?? artworkData }

    var subtitle: String? {
        String(localized: "\(trackCount) songs")
    }

    init(name: String, trackCount: Int, artworkData: Data? = nil, artworkThumbnail: Data? = nil) {
        self.id = UUID(name: name.lowercased(), namespace: EntityNamespaces.artist)
        self.name = name
        self.trackCount = trackCount
        self.artworkData = artworkData
        self.artworkThumbnail = artworkThumbnail
    }
}

// MARK: - Album Entity
struct AlbumEntity: Identifiable, Hashable {
    let id: UUID
    let name: String
    let trackCount: Int
    let artworkData: Data?
    let artworkThumbnail: Data?
    let albumId: Int64?
    let year: String?
    let artistName: String?

    var displayName: String { LibraryFilterType.albums.localizedDisplay(name) }

    /// The thumbnail when the entity cache carried it, the full-size artwork otherwise.
    var displayArtwork: Data? { artworkThumbnail ?? artworkData }

    var subtitle: String? {
        year
    }

    init(
        name: String,
        trackCount: Int,
        artworkData: Data? = nil,
        artworkThumbnail: Data? = nil,
        albumId: Int64? = nil,
        year: String? = nil,
        artistName: String? = nil
    ) {
        if let albumId {
            let uuidString = String(format: "00000000-0000-0000-0000-%012d", albumId)
            self.id = UUID(uuidString: uuidString) ?? UUID()
        } else {
            self.id = UUID(name: name.lowercased(), namespace: EntityNamespaces.album)
        }
        self.name = name
        self.trackCount = trackCount
        self.artworkData = artworkData
        self.artworkThumbnail = artworkThumbnail
        self.albumId = albumId
        self.year = year
        self.artistName = artistName
    }
}

// MARK: - UUID Extension

extension UUID {
    /// Deterministic name-based UUID
    init(name: String, namespace: UUID) {
        var input = Data()
        withUnsafeBytes(of: namespace.uuid) { input.append(contentsOf: $0) }
        input.append(contentsOf: name.utf8)

        var digest = Array(Insecure.SHA1.hash(data: input))
        digest[6] = (digest[6] & 0x0F) | 0x50
        digest[8] = (digest[8] & 0x3F) | 0x80

        let bytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        self.init(uuid: bytes)
    }
}
