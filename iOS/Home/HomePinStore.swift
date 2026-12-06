//
// HomePinStore (iOS)
//
// Observable persistence for user-pinned items shown beside Favorite Songs at
// the top of Home. Backed by UserDefaults so pins survive launches without a
// schema migration.
//

import Foundation
import Observation

@MainActor
@Observable
final class HomePinStore {
    static let shared = HomePinStore()

    private static let defaultsKey = "ios.home.pinnedItems.v1"
    private let defaults: UserDefaults

    private(set) var pinList: HomePinList

    var items: [HomePin] {
        pinList.items
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(HomePinList.self, from: data) {
            self.pinList = decoded
        } else {
            self.pinList = HomePinList()
        }
    }

    func isPinned(_ pin: HomePin) -> Bool {
        pinList.contains(pin)
    }

    @discardableResult
    func toggle(_ pin: HomePin) -> Bool {
        let pinned = pinList.toggle(pin)
        persist()
        return pinned
    }

    func remove(_ pin: HomePin) {
        pinList.remove(pin)
        persist()
    }

    func prune(
        validPlaylistIDs: Set<UUID>,
        validAlbumIDs: Set<Int64>,
        validArtistNames: Set<String>
    ) {
        let pruned = pinList.pruning(
            validPlaylistIDs: validPlaylistIDs,
            validAlbumIDs: validAlbumIDs,
            validArtistNames: validArtistNames
        )
        guard pruned != pinList else { return }
        pinList = pruned
        persist()
    }

    private func persist() {
        if let encoded = try? JSONEncoder().encode(pinList) {
            defaults.set(encoded, forKey: Self.defaultsKey)
        }
    }
}
