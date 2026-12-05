import Foundation
import GRDB
import Testing
@testable import Petrichor

@Test func trackWritesRelativePathAndReadsItBack() throws {
    let dbQueue = try DatabaseQueue()
    try dbQueue.write { db in
        // NOTE: extended beyond the plan's minimal schema (path/title/artist/album) —
        // `Track.encode(to:)` writes every column below, and GRDB's insert fails with
        // "table tracks has no column named ..." if any of them is missing.
        try db.create(table: "tracks") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("folder_id", .integer)
            t.column("path", .text).notNull()
            t.column("title", .text)
            t.column("artist", .text)
            t.column("album", .text)
            t.column("composer", .text)
            t.column("genre", .text)
            t.column("year", .text)
            t.column("duration", .double)
            t.column("format", .text)
            t.column("lossless", .boolean)
            t.column("date_added", .datetime)
            t.column("is_favorite", .boolean)
            t.column("date_favorited", .datetime)
            t.column("play_count", .integer)
            t.column("last_played_date", .datetime)
            t.column("album_artist", .text)
            t.column("track_number", .integer)
            t.column("disc_number", .integer)
            t.column("album_id", .integer)
            t.column("codec", .text)
            t.column("bitrate", .integer)
            t.column("sample_rate", .integer)
            t.column("channels", .integer)
            t.column("is_duplicate", .boolean)
        }
    }

    let url = LibraryPathStore.libraryRoot.appendingPathComponent("Моя музыка/track.mp3")
    let track = Track(url: url)

    try dbQueue.write { db in try track.insert(db) }

    let storedPath = try dbQueue.read { db in
        try String.fetchOne(db, sql: "SELECT path FROM tracks LIMIT 1")
    }
    #expect(storedPath == "Моя музыка/track.mp3")

    let loaded = try dbQueue.read { db in try Track.fetchOne(db) }
    #expect(loaded?.url.standardizedFileURL == url.standardizedFileURL)
}

/// Stable identity (ticket 06): two decodes of the same database row must
/// produce the same `Track.id`, so list diffing and the color/lyrics caches
/// survive reloads. Unpersisted tracks fall back to their path.
@Test func trackIDIsStableAcrossDecodes() throws {
    let dbQueue = try DatabaseQueue()
    try dbQueue.write { db in
        try db.create(table: "tracks") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("folder_id", .integer)
            t.column("path", .text).notNull()
            t.column("filename", .text)
            t.column("title", .text)
            t.column("artist", .text)
            t.column("album", .text)
            t.column("composer", .text)
            t.column("genre", .text)
            t.column("year", .text)
            t.column("duration", .double)
            t.column("format", .text)
            t.column("lossless", .boolean)
            t.column("date_added", .datetime)
            t.column("is_favorite", .boolean)
            t.column("date_favorited", .datetime)
            t.column("play_count", .integer)
            t.column("last_played_date", .datetime)
            t.column("album_artist", .text)
            t.column("track_number", .integer)
            t.column("disc_number", .integer)
            t.column("album_id", .integer)
            t.column("codec", .text)
            t.column("bitrate", .integer)
            t.column("sample_rate", .integer)
            t.column("channels", .integer)
            t.column("is_duplicate", .boolean)
        }
    }

    let url = LibraryPathStore.libraryRoot.appendingPathComponent("Моя музыка/track.mp3")
    let track = Track(url: url)
    try dbQueue.write { db in try track.insert(db) }

    let first = try dbQueue.read { db in try Track.fetchOne(db) }
    let second = try dbQueue.read { db in try Track.fetchOne(db) }

    #expect(first?.id == second?.id)
    #expect(first?.id == "1")

    // Unpersisted track: identity falls back to the file path.
    let ephemeral = Track(url: url)
    #expect(ephemeral.id == url.absoluteString)
}

@Test func trackEncodeDoesNotOverwriteReadOnlyAudioProjections() throws {
    let dbQueue = try DatabaseQueue()
    try dbQueue.write { db in
        try db.create(table: "tracks") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("folder_id", .integer)
            t.column("path", .text).notNull()
            t.column("title", .text)
            t.column("artist", .text)
            t.column("album", .text)
            t.column("composer", .text)
            t.column("genre", .text)
            t.column("year", .text)
            t.column("duration", .double)
            t.column("format", .text)
            t.column("lossless", .boolean)
            t.column("date_added", .datetime)
            t.column("is_favorite", .boolean)
            t.column("date_favorited", .datetime)
            t.column("play_count", .integer)
            t.column("last_played_date", .datetime)
            t.column("album_artist", .text)
            t.column("track_number", .integer)
            t.column("disc_number", .integer)
            t.column("album_id", .integer)
            t.column("codec", .text)
            t.column("bitrate", .integer)
            t.column("sample_rate", .integer)
            t.column("channels", .integer)
            t.column("is_duplicate", .boolean)
        }
        try db.execute(
            sql: """
            INSERT INTO tracks (
                path, title, artist, album, composer, genre, year, duration, format,
                is_favorite, play_count, codec, bitrate, sample_rate, channels
            ) VALUES (
                'Моя музыка/song.mp3', 'Song', 'Artist', 'Album', '', '', '', 180, 'mp3',
                0, 0, 'mp3', 320, 44100, 2
            )
            """
        )
    }

    guard var loaded = try dbQueue.read({ db in try Track.fetchOne(db) }) else {
        Issue.record("Expected inserted track")
        return
    }
    #expect(loaded.codec == "mp3")
    #expect(loaded.bitrate == 320)
    #expect(loaded.sampleRate == 44100)
    #expect(loaded.channels == 2)

    // Mutate read-only projection fields in memory and persist lightweight fields.
    loaded.title = "Updated Song"
    loaded.codec = "corrupted"
    loaded.bitrate = 999
    loaded.sampleRate = 1
    loaded.channels = 9
    try dbQueue.write { db in try loaded.update(db) }

    let reloaded = try dbQueue.read { db in try Track.fetchOne(db) }
    #expect(reloaded?.title == "Updated Song")
    #expect(reloaded?.codec == "mp3")
    #expect(reloaded?.bitrate == 320)
    #expect(reloaded?.sampleRate == 44100)
    #expect(reloaded?.channels == 2)
}

@Test func folderStoresRelativePathAndDropsSecurityBookmarkOnIOS() throws {
    let dbQueue = try DatabaseQueue()
    try dbQueue.write { db in
        try db.create(table: "folders") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("path", .text).notNull()
            t.column("name", .text).notNull()
            t.column("track_count", .integer).notNull()
            t.column("date_added", .datetime).notNull()
            t.column("date_updated", .datetime).notNull()
            t.column("bookmark_data", .blob)
            t.column("shasum_hash", .text)
        }
    }

    let url = LibraryPathStore.libraryRoot.appendingPathComponent("Моя музыка")
    let folder = Folder(url: url, bookmarkData: Data([0xDE, 0xAD]))
    try dbQueue.write { db in try folder.insert(db) }

    let stored = try dbQueue.read { db in
        try Row.fetchOne(db, sql: "SELECT path, bookmark_data FROM folders LIMIT 1")
    }
    #expect(stored?["path"] as String? == "Моя музыка")
    #expect(stored?["bookmark_data"] as Data? == nil)
}
