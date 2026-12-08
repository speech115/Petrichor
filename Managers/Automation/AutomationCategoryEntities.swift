//
// Automation App Intents - Category & Playlist Entities
//

import AppIntents
import Foundation

struct AlbumArtistAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Album Artist")
    static var defaultQuery = AlbumArtistAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AlbumArtistAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [AlbumArtistAppEntity] {
        ids.map(AlbumArtistAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [AlbumArtistAppEntity] {
        AutomationLibrary.suggestions(.albumArtists, AlbumArtistAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [AlbumArtistAppEntity] {
        AutomationLibrary.matches(.albumArtists, string, AlbumArtistAppEntity.init(name:))
    }
}

struct ComposerAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Composer")
    static var defaultQuery = ComposerAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ComposerAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [ComposerAppEntity] {
        ids.map(ComposerAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [ComposerAppEntity] {
        AutomationLibrary.suggestions(.composers, ComposerAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [ComposerAppEntity] {
        AutomationLibrary.matches(.composers, string, ComposerAppEntity.init(name:))
    }
}

struct GenreAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Genre")
    static var defaultQuery = GenreAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct GenreAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [GenreAppEntity] {
        ids.map(GenreAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [GenreAppEntity] {
        AutomationLibrary.suggestions(.genres, GenreAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [GenreAppEntity] {
        AutomationLibrary.matches(.genres, string, GenreAppEntity.init(name:))
    }
}

struct DecadeAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Decade")
    static var defaultQuery = DecadeAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DecadeAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [DecadeAppEntity] {
        ids.map(DecadeAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [DecadeAppEntity] {
        AutomationLibrary.suggestions(.decades, DecadeAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [DecadeAppEntity] {
        AutomationLibrary.matches(.decades, string, DecadeAppEntity.init(name:))
    }
}

struct YearAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Year")
    static var defaultQuery = YearAppEntityQuery()
    var id: String { name }
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct YearAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for ids: [String]) async throws -> [YearAppEntity] {
        ids.map(YearAppEntity.init(name:))
    }

    @MainActor
    func suggestedEntities() async throws -> [YearAppEntity] {
        AutomationLibrary.suggestions(.years, YearAppEntity.init(name:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [YearAppEntity] {
        AutomationLibrary.matches(.years, string, YearAppEntity.init(name:))
    }
}

// MARK: - Playlist entity

struct PlaylistAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist")
    static var defaultQuery = PlaylistEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlaylistAppEntity] {
        allPlaylists().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistAppEntity] {
        allPlaylists()
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistAppEntity] {
        AutomationLibrary.filterByName(allPlaylists(), matching: string, name: \.name)
    }

    @MainActor
    private func allPlaylists() -> [PlaylistAppEntity] {
        (AppCoordinator.shared?.playlistManager.playlists ?? [])
            .map { PlaylistAppEntity(id: $0.id, name: $0.name) }
    }
}
