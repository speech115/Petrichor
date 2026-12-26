import Foundation
import GRDB
import Testing
@testable import Petrichor

// Pins for the track records: the columns `FullTrack` and `Track` read and write.

private let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)

private func pinnedFullTrack(folderId: Int64 = 7, albumId: Int64? = 9) -> FullTrack {
    var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Pins/full.flac"))
    track.trackId = 41
    track.folderId = folderId
    track.title = "Title"
    track.artist = "Artist"
    track.album = "Album"
    track.composer = "Composer"
    track.genre = "Genre"
    track.year = "1999"
    track.duration = 245.5
    track.trackArtworkData = Data([1, 2, 3])
    track.isFavorite = true
    track.playCount = 12
    track.lastPlayedDate = pinnedDate.addingTimeInterval(1)
    track.dateFavorited = pinnedDate.addingTimeInterval(2)
    track.albumArtist = "Album Artist"
    track.trackNumber = 3
    track.totalTracks = 11
    track.discNumber = 1
    track.totalDiscs = 2
    track.rating = 4
    track.compilation = true
    track.releaseDate = "1999-02-03"
    track.originalReleaseDate = "1998"
    pinFileAndSortColumns(&track)
    track.albumId = albumId
    track.extendedMetadata = ExtendedMetadata(isrc: "USRC17607839", mood: "calm")
    return track
}

private func pinFileAndSortColumns(_ track: inout FullTrack) {
    track.bpm = 128
    track.mediaType = "CD"
    track.bitrate = 1000
    track.sampleRate = 96000
    track.channels = 2
    track.codec = "flac"
    track.bitDepth = 24
    track.lossless = true
    track.fileSize = 123_456
    track.dateAdded = pinnedDate
    track.dateModified = pinnedDate.addingTimeInterval(3)
    track.isDuplicate = true
    track.primaryTrackId = 41
    track.duplicateGroupId = "group"
    track.sortTitle = "Sort Title"
    track.sortArtist = "Sort Artist"
    track.sortAlbum = "Sort Album"
    track.sortAlbumArtist = "Sort Album Artist"
}

@Test func fullTrackEncodesEveryColumn() throws {
    let expected: [String: (any DatabaseValueConvertible)?] = [
        "id": 41,
        "folder_id": 7,
        "path": LibraryPathStore.storedPath(for: LibraryPathStore.libraryRoot.appendingPathComponent("Pins/full.flac")),
        "filename": "full.flac",
        "title": "Title",
        "artist": "Artist", "album": "Album", "composer": "Composer", "genre": "Genre", "year": "1999",
        "duration": 245.5, "format": "flac", "date_added": pinnedDate, "track_artwork_data": Data([1, 2, 3]),
        "is_favorite": true, "date_favorited": pinnedDate.addingTimeInterval(2), "play_count": 12,
        "last_played_date": pinnedDate.addingTimeInterval(1), "album_artist": "Album Artist", "track_number": 3,
        "total_tracks": 11, "disc_number": 1, "total_discs": 2, "rating": 4, "compilation": true,
        "release_date": "1999-02-03", "original_release_date": "1998", "bpm": 128, "media_type": "CD",
        "bitrate": 1000, "sample_rate": 96000, "channels": 2, "codec": "flac", "bit_depth": 24, "lossless": true,
        "file_size": 123_456, "date_modified": pinnedDate.addingTimeInterval(3), "is_duplicate": true,
        "primary_track_id": 41, "duplicate_group_id": "group", "sort_title": "Sort Title",
        "sort_artist": "Sort Artist", "sort_album": "Sort Album", "sort_album_artist": "Sort Album Artist",
        "album_id": 9, "extended_metadata": #"{"isrc":"USRC17607839","mood":"calm"}"#
    ]
    #expect(try pinnedFullTrack().databaseDictionary == expected.mapValues { $0?.databaseValue ?? .null })

    let blank = try FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Pins/blank.mp3")).databaseDictionary
    #expect(Set(blank.keys) == Set(expected.keys))
    #expect(blank["title"] == "blank".databaseValue && blank["artist"] == "Unknown Artist".databaseValue)
    #expect(blank["extended_metadata"] == "{}".databaseValue && blank["track_number"] == .null)
    #expect(blank["compilation"] == false.databaseValue && blank["is_duplicate"] == false.databaseValue)
    #expect(blank["date_added"] != .null)
}

/// Field-by-field description, leaving out the random `id` and the URL
/// (compared standardized by the caller).
private func fieldDump(_ value: Any?) -> [String] {
    guard let value else { return [] }
    return Mirror(reflecting: value).children.compactMap { child in
        ["id", "url"].contains(child.label) ? nil : "\(child.label ?? "?")=\(String(describing: child.value))"
    }
}

@Test func fullTrackRoundTripsThroughTheSchema() throws {
    let (manager, directory) = try makeTestDatabaseManager()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (stored, loaded, blank, loadedBlank) = try manager.dbQueue.write { db -> (FullTrack, FullTrack?, FullTrack, FullTrack?) in
        let album = Album(title: "Pinned")
        try album.insert(db)
        let folderId = try insertLibraryRootFolder(db)
        let stored = pinnedFullTrack(folderId: folderId, albumId: album.id)
        try stored.insert(db)
        var blank = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Pins/blank.mp3"))
        blank.folderId = folderId
        blank.dateAdded = pinnedDate
        try blank.insert(db)
        blank.trackId = db.lastInsertedRowID
        return (
            stored, try FullTrack.filter(FullTrack.Columns.trackId == 41).fetchOne(db),
            blank, try FullTrack.filter(FullTrack.Columns.trackId == blank.trackId).fetchOne(db)
        )
    }
    #expect(fieldDump(loaded) == fieldDump(stored))
    #expect(loaded?.url.standardizedFileURL == stored.url.standardizedFileURL)
    #expect(fieldDump(loadedBlank) == fieldDump(blank))
    let nullCompilation = try manager.dbQueue.write { db in
        try db.execute(sql: "UPDATE tracks SET compilation = NULL, extended_metadata = 'not json' WHERE id = 41")
        return try FullTrack.filter(FullTrack.Columns.trackId == 41).fetchOne(db)
    }
    #expect(nullCompilation?.compilation == false && nullCompilation?.extendedMetadata == nil)
}

@Test func trackDecodesTheLightweightColumnsAndEncodesTheWritableOnes() throws {
    #expect(Track.lightweightSelection.map(\.name) == [
        "id", "folder_id", "path", "title", "artist", "album", "composer", "genre", "year", "duration", "format",
        "lossless", "codec", "bitrate", "sample_rate", "channels", "date_added", "is_favorite", "date_favorited",
        "play_count", "last_played_date", "album_artist", "track_number", "disc_number", "album_id", "is_duplicate"
    ])
    var track = Track(url: LibraryPathStore.libraryRoot.appendingPathComponent("Pins/light.mp3"))
    track.dateAdded = pinnedDate
    #expect(Set(try track.databaseDictionary.keys) == [
        "id", "folder_id", "path", "title", "artist", "album", "composer", "genre", "year", "duration", "format",
        "lossless", "date_added", "is_favorite", "date_favorited", "play_count", "last_played_date",
        "album_artist", "track_number", "disc_number", "album_id"
    ])
    let columns: [Column] = [
        Track.Columns.trackId, Track.Columns.filename, Track.Columns.sampleRate, Track.Columns.isDuplicate,
        Track.Columns.lastPlayedDate, Track.Columns.albumArtist
    ]
    #expect(columns.map(\.name) == ["id", "filename", "sample_rate", "is_duplicate", "last_played_date", "album_artist"])
}

@Test func fullTrackQualityScoreRanksFormatsAndMetadata() {
    func score(_ format: String, bitrate: Int? = nil, lossless: Bool? = false, _ configure: (inout FullTrack) -> Void = { _ in }) -> Int {
        var track = FullTrack(url: URL(fileURLWithPath: "/pins/q.\(format)"))
        track.title = ""
        track.bitrate = bitrate
        track.lossless = lossless
        configure(&track)
        return track.qualityScore
    }
    #expect(score("flac", lossless: true) == 1000)
    #expect(score("dsf", lossless: true) == 1200)
    #expect(score("dff", lossless: true) == 1200)
    #expect([320, 256, 192, 128].map { score("mp3", bitrate: $0) } == [800, 600, 400, 200])
    #expect([256, 192, 96].map { score("m4a", bitrate: $0) } == [700, 500, 300])
    #expect(score("aac", bitrate: 256) == 700)
    #expect([192, 96].map { score("ogg", bitrate: $0) } == [600, 400])
    #expect([128, 64].map { score("opus", bitrate: $0) } == [650, 450])
    #expect(score("oga", bitrate: 128) == 650)
    #expect([192, 96].map { score("mpc", bitrate: $0) } == [600, 400])
    #expect(score("spx") == 300 && score("wma") == 100 && score("mp3") == 200)
    #expect(score("wma") { $0.title = "Song" } == 150)
    #expect(score("wma") { $0.title = "Unknown Title" } == 100)
    #expect(score("wma") { $0.artist = "Someone"; $0.album = "Record" } == 200)
    #expect(score("wma") { $0.albumArtist = ""; $0.trackNumber = 1; $0.year = "2001" } == 175)
    #expect(score("wma") { $0.albumArtworkData = Data([1]) } == 200)
    #expect([96000, 48000, 44100].map { rate in score("wma") { $0.sampleRate = rate } } == [200, 150, 100])
    #expect([24, 16].map { depth in score("wma") { $0.bitDepth = depth } } == [150, 100])
}
