//
// HomePin (Core)
//
// User-pinned destinations shown alongside Favorite Songs at the top of iOS
// Home, mirroring Apple Music's 6-slot Pinned grid. Favorite Songs permanently
// holds slot 1, leaving up to 5 user-managed pins.
//

import Foundation

enum HomePin: Hashable, Codable, Sendable, Identifiable {
    case playlist(UUID)
    case album(Int64)
    case artist(String)

    var id: String {
        switch self {
        case .playlist(let uuid): "playlist:\(uuid.uuidString)"
        case .album(let albumId): "album:\(albumId)"
        case .artist(let name): "artist:\(name)"
        }
    }
}

struct HomePinList: Equatable, Codable, Sendable {
    /// Favorite Songs owns the first slot on Home, so user pins cap at 5
    /// (6 tiles total, matching Apple Music's Pinned grid).
    static let maxUserPins = 5

    private(set) var items: [HomePin]

    init(items: [HomePin] = []) {
        var seen: Set<HomePin> = []
        var unique: [HomePin] = []
        for item in items where seen.insert(item).inserted {
            unique.append(item)
        }
        if unique.count > Self.maxUserPins {
            self.items = Array(unique.suffix(Self.maxUserPins))
        } else {
            self.items = unique
        }
    }

    func contains(_ pin: HomePin) -> Bool {
        items.contains(pin)
    }

    /// Toggles membership and returns `true` if `pin` is now pinned.
    /// Adding past `maxUserPins` evicts the oldest user pin so pinning never
    /// silently fails.
    @discardableResult
    mutating func toggle(_ pin: HomePin) -> Bool {
        if let index = items.firstIndex(of: pin) {
            items.remove(at: index)
            return false
        }
        items.append(pin)
        if items.count > Self.maxUserPins {
            items.removeFirst(items.count - Self.maxUserPins)
        }
        return true
    }

    mutating func remove(_ pin: HomePin) {
        items.removeAll { $0 == pin }
    }

    /// Drops pins whose underlying playlist, album, or artist no longer exists.
    func pruning(
        validPlaylistIDs: Set<UUID>,
        validAlbumIDs: Set<Int64>,
        validArtistNames: Set<String>
    ) -> HomePinList {
        let kept = items.filter { pin in
            switch pin {
            case .playlist(let id): validPlaylistIDs.contains(id)
            case .album(let id): validAlbumIDs.contains(id)
            case .artist(let name): validArtistNames.contains(name)
            }
        }
        return HomePinList(items: kept)
    }
}
