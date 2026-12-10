//
// LibraryNavigation (iOS)
//
// Resolves a library filter item to the destination it opens and the album
// entity it names. One copy each, instead of the per-screen duplicates in
// ContentView and CategoryItemsView.
//

import SwiftUI

@MainActor
enum LibraryNavigation {
    /// Pre-indexed album lookup for grid views so resolving each card is O(1)
    /// instead of linearly scanning `libraryManager.albumEntities` per card.
    struct AlbumLookup {
        private let byId: [Int64: AlbumEntity]
        private let byName: [String: AlbumEntity]

        var isEmpty: Bool { byId.isEmpty && byName.isEmpty }

        init(albums: [AlbumEntity]) {
            var idMap: [Int64: AlbumEntity] = [:]
            var nameMap: [String: AlbumEntity] = [:]
            idMap.reserveCapacity(albums.count)
            nameMap.reserveCapacity(albums.count)
            for album in albums {
                if let albumId = album.albumId, idMap[albumId] == nil {
                    idMap[albumId] = album
                }
                if nameMap[album.name] == nil {
                    nameMap[album.name] = album
                }
            }
            byId = idMap
            byName = nameMap
        }

        func albumEntity(for item: LibraryFilterItem) -> AlbumEntity? {
            if let albumId = item.albumId {
                return byId[albumId]
            }
            return byName[item.name]
        }
    }

    /// In-memory album entity for a filter item: id first, then name.
    static func albumEntity(
        for item: LibraryFilterItem,
        libraryManager: LibraryManager
    ) -> AlbumEntity? {
        if let albumId = item.albumId {
            return libraryManager.albumEntities.first { $0.albumId == albumId }
        }
        return libraryManager.albumEntities.first { $0.name == item.name }
    }

    /// Artists and albums get their detail pages; everything else (genres,
    /// years, composers, album artists) becomes a plain filtered track list.
    static func destination(
        for filterType: LibraryFilterType,
        item: LibraryFilterItem,
        libraryManager: LibraryManager
    ) -> LibraryDestination {
        switch filterType {
        case .artists:
            return .artist(name: item.name)
        case .albums:
            return .album(
                albumEntity(for: item, libraryManager: libraryManager)
                    ?? AlbumEntity(name: item.name, trackCount: item.count)
            )
        default:
            return .tracks(item)
        }
    }
}
