//
// Automation App Intents - Content Play & Queue Intents
//

import AppIntents
import Foundation

// MARK: - Content (play)

struct PlayArtistIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Artist"
    static var description = IntentDescription("Plays songs by an artist in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Artist")
    var artist: ArtistAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .artists, value: artist.name)
        return .result()
    }
}

struct PlayAlbumIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Album"
    static var description = IntentDescription("Plays an album in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Album")
    var album: AlbumAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.playAlbum(name: album.name, albumId: album.albumId)
        return .result()
    }
}

struct PlayAlbumArtistIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Album Artist"
    static var description = IntentDescription("Plays songs by an album artist in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Album Artist")
    var albumArtist: AlbumArtistAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .albumArtists, value: albumArtist.name)
        return .result()
    }
}

struct PlayComposerIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Composer"
    static var description = IntentDescription("Plays songs by a composer in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Composer")
    var composer: ComposerAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .composers, value: composer.name)
        return .result()
    }
}

struct PlayGenreIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Genre"
    static var description = IntentDescription("Plays songs of a genre in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Genre")
    var genre: GenreAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .genres, value: genre.name)
        return .result()
    }
}

struct PlayDecadeIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Decade"
    static var description = IntentDescription("Plays songs from a decade in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Decade")
    var decade: DecadeAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .decades, value: decade.name)
        return .result()
    }
}

struct PlayYearIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Year"
    static var description = IntentDescription("Plays songs from a year in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Year")
    var year: YearAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play(filterType: .years, value: year.name)
        return .result()
    }
}

struct PlayPlaylistIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Playlist"
    static var description = IntentDescription("Plays a playlist in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Playlist")
    var playlist: PlaylistAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = await AutomationManager.shared.playPlaylist(id: playlist.id)
        return .result()
    }
}

// MARK: - Content (queue)

struct AddAlbumToQueueIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Album to Queue"
    static var description = IntentDescription("Adds an album to the end of the queue in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Album")
    var album: AlbumAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.enqueueAlbum(name: album.name, albumId: album.albumId, playNext: false)
        return .result()
    }
}

struct PlayAlbumNextIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Album Next"
    static var description = IntentDescription("Queues an album to play next in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Album")
    var album: AlbumAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.enqueueAlbum(name: album.name, albumId: album.albumId, playNext: true)
        return .result()
    }
}

struct AddPlaylistToQueueIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Playlist to Queue"
    static var description = IntentDescription("Adds a playlist to the end of the queue in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Playlist")
    var playlist: PlaylistAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        await AutomationManager.shared.enqueuePlaylist(id: playlist.id, playNext: false)
        return .result()
    }
}

struct PlayPlaylistNextIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Playlist Next"
    static var description = IntentDescription("Queues a playlist to play next in Petrichor.")
    static var openAppWhenRun = true

    @Parameter(title: "Playlist")
    var playlist: PlaylistAppEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        await AutomationManager.shared.enqueuePlaylist(id: playlist.id, playNext: true)
        return .result()
    }
}
