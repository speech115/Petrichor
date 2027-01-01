import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing
@testable import Petrichor

// Pins for the `Models/` layer: what callers and the database observe from
// the library filters, playlists and saved playback state. Track records are
// pinned in `TrackRecordCharacterizationTests`.

// MARK: - Library filters

private func filterTrack(
    artist: String = "Unknown Artist",
    album: String = "Unknown Album",
    albumArtist: String? = nil,
    composer: String = "Unknown Composer",
    genre: String = "Unknown Genre",
    year: String = "Unknown Year"
) -> Track {
    var track = Track(url: URL(fileURLWithPath: "/pins/\(UUID().uuidString).mp3"))
    track.artist = artist
    track.album = album
    track.albumArtist = albumArtist
    track.composer = composer
    track.genre = genre
    track.year = year
    return track
}

@Test func libraryFilterTypeTables() {
    let all = LibraryFilterType.allCases
    #expect(all.map(\.rawValue) == ["Artists", "Albums", "Album Artists", "Composers", "Genres", "Decades", "Years"])
    #expect(all.map(\.stableIndex) == [0, 1, 2, 3, 4, 5, 6])
    #expect(all.map(\.unknownPlaceholder) == [
        "Unknown Artist", "Unknown Album", "Unknown Album Artist", "Unknown Composer",
        "Unknown Genre", "Unknown Decade", "Unknown Year"
    ])
    let icons = [
        Icons.opticalDiscFill, Icons.person2CropSquareStackFill, Icons.person2Wave2Fill,
        Icons.musicPagesFill, Icons.calendarBadgeClock, Icons.calendarCircleFill
    ]
    #expect(all.map(\.icon) == [Icons.personFill] + icons)
    #expect(all.map(\.allItemIcon) == [Icons.person2Fill] + icons)
    #expect(all.map(\.artistRole) == [
        TrackArtist.Role.artist, nil, TrackArtist.Role.albumArtist, TrackArtist.Role.composer, nil, nil, nil
    ])
    #expect(all.map(\.usesMultiArtistParsing) == [true, false, true, true, false, false, false])
    for type in all {
        #expect(type.localizedDisplay(type.unknownPlaceholder) == type.localizedUnknownPlaceholder)
        #expect(type.localizedDisplay("Кино") == "Кино")
        #expect(LibraryFilterItem(name: "", count: 1, filterType: type).name == type.unknownPlaceholder)
    }
}

@Test func libraryFilterTypeReadsTrackValues() {
    var track = filterTrack(artist: "A feat. B", album: "Al", composer: "C", genre: "G", year: "1987-05-01")
    #expect(LibraryFilterType.allCases.map { $0.getValue(from: track) } == [
        "A feat. B", "Al", "", "C", "G", "1980s", "1987-05-01"
    ])
    let decades = ["abc": "Unknown Decade", "": "Unknown Decade", "1850": "1850s", "-12": "-10s", "2009": "2000s"]
    for (year, decade) in decades {
        track.year = year
        #expect(LibraryFilterType.decades.getValue(from: track) == decade)
    }
}

@Test func libraryFilterTypeMatchesTracks() {
    let unknownDecade = LibraryFilterType.decades.unknownPlaceholder
    let decadeCases: [(year: String, filter: String, matches: Bool)] = [
        ("", unknownDecade, true), ("Unknown Year", unknownDecade, true), ("abc", unknownDecade, true),
        ("1850", unknownDecade, true), ("2150", unknownDecade, true), ("1999", unknownDecade, false),
        ("1900", unknownDecade, false), ("2100", unknownDecade, false),
        ("1999", "1990s", true), ("1999-01-01", "1990s", true), ("1989", "1990s", false), ("abc", "1990s", false)
    ]
    for item in decadeCases {
        #expect(LibraryFilterType.decades.trackMatches(filterTrack(year: item.year), filterValue: item.filter) == item.matches)
    }
    let artists = LibraryFilterType.artists
    #expect(artists.trackMatches(filterTrack(artist: "A feat. B"), filterValue: "B"))
    #expect(artists.trackMatches(filterTrack(artist: "A feat. B"), filterValue: "b"))
    #expect(!artists.trackMatches(filterTrack(artist: "A feat. B"), filterValue: "C"))
    #expect(artists.trackMatches(filterTrack(artist: ""), filterValue: "Unknown Artist"))
    #expect(artists.trackMatches(filterTrack(artist: "Unknown Artist"), filterValue: "Unknown Artist"))
    #expect(!artists.trackMatches(filterTrack(artist: "A"), filterValue: "Unknown Artist"))
    #expect(LibraryFilterType.albums.trackMatches(filterTrack(album: "Al"), filterValue: "Al"))
    #expect(!LibraryFilterType.albums.trackMatches(filterTrack(album: "Al"), filterValue: "al"))
    #expect(LibraryFilterType.albums.trackMatches(filterTrack(album: ""), filterValue: "Unknown Album"))
    #expect(LibraryFilterType.albumArtists.trackMatches(filterTrack(), filterValue: "Unknown Album Artist"))
}

private func sortedItems(_ type: LibraryFilterType, _ tracks: [Track]) -> [String] {
    type.getFilterItems(from: tracks).map { "\($0.name):\($0.count)" }.sorted()
}

@Test func libraryFilterTypeGroupsTracksIntoItems() {
    let albums = ["X", "X", "", "Y"].map { filterTrack(album: $0) }
    #expect(sortedItems(.albums, albums) == ["Unknown Album:1", "X:2", "Y:1"])
    let artists = ["A feat. B", "a", "B", ""].map { filterTrack(artist: $0) }
    #expect(sortedItems(.artists, artists) == ["A:2", "B:2", "Unknown Artist:1"])
    let years = ["1987", "1981", "abc", "1850"].map { filterTrack(year: $0) }
    #expect(sortedItems(.decades, years) == ["1850s:1", "1980s:2", "Unknown Decade:1"])
    #expect(LibraryFilterType.genres.getFilterItems(from: []).isEmpty)
}

/// Every item's count is the number of tracks `trackMatches` accepts for it,
/// except "Unknown Decade", which also takes the years outside 1900...2100.
@Test(arguments: FuzzText.seeds(40))
func libraryFilterItemsAgreeWithTrackMatching(seed: UInt64) {
    var rng = SeededGenerator(seed: seed)
    let names = ["A", "B", "a", "A feat. B", "B; C", "", "Unknown Artist", "Unknown Composer", "Unknown Album Artist"]
    let years = ["1987", "1999-12-31", "2005", "", "Unknown Year", "abc", "1850", "2150", "0"]
    let tracks = (0..<Int.random(in: 0...12, using: &rng)).map { _ in
        filterTrack(
            artist: names.randomElement(using: &rng) ?? "",
            album: names.randomElement(using: &rng) ?? "",
            albumArtist: Bool.random(using: &rng) ? nil : names.randomElement(using: &rng),
            composer: names.randomElement(using: &rng) ?? "",
            genre: names.randomElement(using: &rng) ?? "",
            year: years.randomElement(using: &rng) ?? ""
        )
    }
    for type in LibraryFilterType.allCases {
        for item in type.getFilterItems(from: tracks) {
            let matched = tracks.filter { type.trackMatches($0, filterValue: item.name) }.count
            if type == .decades && item.name == type.unknownPlaceholder {
                let outOfRange = tracks.filter { Int($0.year.prefix(4)).map { $0 < 1900 || $0 > 2100 } ?? false }.count
                #expect(matched == item.count + outOfRange)
            } else {
                #expect(matched == item.count, "\(type) \(item.name)")
            }
        }
        if !type.usesMultiArtistParsing {
            #expect(type.getFilterItems(from: tracks).reduce(0) { $0 + $1.count } == tracks.count)
        }
    }
}

// MARK: - Playlists

@Test func defaultSmartPlaylistsKeepTheirCriteria() {
    let playlists = BuiltInPlaylist.allCases.map { $0.makePlaylist() }
    #expect(playlists.map(\.name) == [BuiltInPlaylist.favorites.rawValue, BuiltInPlaylist.mostPlayed.rawValue, BuiltInPlaylist.recentlyPlayed.rawValue])
    #expect(playlists.allSatisfy { $0.type == .smart && !$0.isUserEditable && !$0.isContentEditable })
    #expect(playlists.allSatisfy { $0.tracks.isEmpty && $0.coverArtworkData == nil })
    #expect(playlists.map(\.smartCriteria) == [
        SmartPlaylistCriteria(
            rules: [.init(field: "isFavorite", condition: .equals, value: "true")],
            sortBy: "dateFavorited", sortAscending: false
        ),
        SmartPlaylistCriteria(
            rules: [.init(field: "playCount", condition: .greaterThanOrEqual, value: "5")],
            limit: 25, sortBy: "playCount", sortAscending: false
        ),
        SmartPlaylistCriteria(
            rules: [.init(field: "lastPlayedDate", condition: .greaterThan, value: "7days")],
            limit: 25, sortBy: "lastPlayedDate", sortAscending: false
        )
    ])
}

@Test func smartCriteriaJSONKeepsItsKeysAndDefaults() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let criteria = SmartPlaylistCriteria(
        rules: [.init(field: "playCount", condition: .greaterThanOrEqual, value: "5")],
        limit: 25, sortBy: "playCount", sortAscending: false
    )
    #expect(String(decoding: try encoder.encode(criteria), as: UTF8.self) == #"{"autoUpdate":true,"limit":25,"matchType":"all","#
        + #""rules":[{"condition":"greaterThanOrEqual","field":"playCount","value":"5"}],"sortAscending":false,"sortBy":"playCount"}"#)
    let legacy = #"{"matchType":"any","rules":[{"field":"genre","condition":"contains","value":"Rock"}]}"#
    #expect(try JSONDecoder().decode(SmartPlaylistCriteria.self, from: Data(legacy.utf8)) == SmartPlaylistCriteria(
        matchType: .any, rules: [.init(field: "genre", condition: .contains, value: "Rock")]
    ))
    #expect(SmartPlaylistCriteria.Condition.allAffirmativeTwins == [
        .notEquals: .equals, .notContains: .contains, .notStartsWith: .startsWith, .notEndsWith: .endsWith
    ])
}

private extension SmartPlaylistCriteria.Condition {
    static let all: [Self] = [
        .contains, .equals, .startsWith, .endsWith, .regex, .notEquals, .notContains, .notStartsWith,
        .notEndsWith, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual
    ]
    static var allAffirmativeTwins: [Self: Self] {
        Dictionary(uniqueKeysWithValues: all.compactMap { condition in condition.affirmativeTwin.map { (condition, $0) } })
    }
}

@Test func playlistRowsRoundTripAndOmitAbsentCriteria() throws {
    let regular = Playlist(name: "Road", tracks: [], coverArtworkData: Data([1, 2]))
    let smart = Playlist(name: "Smart", criteria: SmartPlaylistCriteria(rules: [.init(field: "genre", condition: .contains, value: "x")]))
    let regularRow = try regular.databaseDictionary
    #expect(Set(regularRow.keys) == [
        "id", "name", "type", "is_user_editable", "is_content_editable", "date_created", "date_modified",
        "cover_artwork_data", "sort_order"
    ])
    #expect(regularRow["type"] == "regular".databaseValue)
    let smartRow = try smart.databaseDictionary
    let storedCriteria = try #require(smartRow["smart_criteria"].flatMap { String.fromDatabaseValue($0) })
    #expect(try JSONDecoder().decode(SmartPlaylistCriteria.self, from: Data(storedCriteria.utf8)) == smart.smartCriteria)
    #expect(smartRow["is_content_editable"] == false.databaseValue)

    let dbQueue = try DatabaseQueue()
    try dbQueue.write { db in
        try db.execute(sql: """
            CREATE TABLE playlists (id TEXT PRIMARY KEY, name TEXT, type TEXT, is_user_editable BOOLEAN,
            is_content_editable BOOLEAN, date_created DATETIME, date_modified DATETIME, cover_artwork_data BLOB,
            smart_criteria TEXT, sort_order INTEGER)
            """)
        try regular.insert(db)
        try smart.insert(db)
        try db.execute(sql: "INSERT INTO playlists VALUES ('bad', 'Odd', 'weird', 1, 1, '2024-01-01', '2024-01-01', NULL, 'nope', 3)")
    }
    let loaded = try dbQueue.read { db in try Playlist.fetchAll(db) }
    #expect(loaded.map(\.name) == ["Road", "Smart", "Odd"])
    #expect(loaded[0].id == regular.id && loaded[0].coverArtworkData == Data([1, 2]) && loaded[0].smartCriteria == nil)
    #expect(loaded[1].smartCriteria == smart.smartCriteria && loaded[1].type == .smart && loaded[1].tracks.isEmpty)
    #expect(loaded[2].type == .regular && loaded[2].smartCriteria == nil && loaded[2].sortOrder == 3)
}

private func playlistTrack(_ id: Int64, album: Int64?, artwork: Data?) -> Track {
    var track = Track(url: URL(fileURLWithPath: "/pins/\(id).mp3"))
    track.trackId = id
    track.albumId = album
    track.albumArtworkData = artwork
    return track
}

@Test func playlistAddsAndRemovesTracksOnlyWhenEditable() {
    var playlist = Playlist(name: "Edit")
    playlist.addTrack(playlistTrack(1, album: nil, artwork: nil))
    playlist.addTrack(playlistTrack(1, album: nil, artwork: nil))
    playlist.addTrack(playlistTrack(2, album: nil, artwork: nil))
    #expect(playlist.tracks.compactMap(\.trackId) == [1, 2])
    playlist.removeTrack(playlistTrack(1, album: 9, artwork: nil))
    #expect(playlist.tracks.compactMap(\.trackId) == [2])
    playlist.addTrack(Track(url: URL(fileURLWithPath: "/pins/loose.mp3")))
    playlist.removeTrack(Track(url: URL(fileURLWithPath: "/pins/loose.mp3")))
    #expect(playlist.tracks.map(\.id) == ["2"])
    var smart = Playlist(name: "Smart", criteria: SmartPlaylistCriteria())
    smart.addTrack(playlistTrack(3, album: nil, artwork: nil))
    #expect(smart.tracks.isEmpty)
    #expect(playlist.totalDuration == 0 && playlist.trackLimit == nil)
    #expect(Playlist(name: "Top", criteria: SmartPlaylistCriteria(limit: 25)).trackLimit == 25)
}

private let collagePalette: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1), (1, 1, 0)]

private func solidArtwork(_ index: Int) -> Data {
    let (red, green, blue) = collagePalette[index]
    let color = CGColor(red: red, green: green, blue: blue, alpha: 1)
    return makeTestImage(width: 32, height: 32, backgroundColor: color, accentColor: color)
}

/// The palette index nearest to each quadrant center, in drawing order:
/// bottom-left, bottom-right, top-left, top-right (Core Graphics user space).
private func collageQuadrants(_ data: Data?) -> [Int] {
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
    let width = CGFloat(image.width), height = CGFloat(image.height)
    return [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)].map { fx, fy in
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
            context?.draw(image, in: CGRect(x: -fx * width, y: -fy * height, width: width, height: height))
        }
        let rgb = pixel.prefix(3).map { CGFloat($0) / 255 }
        let distances = collagePalette.map { pow($0.0 - rgb[0], 2) + pow($0.1 - rgb[1], 2) + pow($0.2 - rgb[2], 2) }
        return distances.indices.min { distances[$0] < distances[$1] } ?? -1
    }
}

@Test func playlistCollageLaysOutUpToFourCovers() async {
    let layouts: [(albums: [Int64?], quadrants: [Int])] = [
        ([10], [0, 0, 0, 0]),
        ([10, 20], [0, 1, 1, 0]),
        ([10, 20, 30], [0, 1, 2, 0]),
        ([10, 20, 30, 40], [0, 1, 2, 3]),
        ([10, 10, 20, 30, 40], [0, 2, 3, 4]),
        ([10, nil, 10, 20], [0, 3, 1, 2])
    ]
    for layout in layouts {
        let tracks = layout.albums.enumerated().map { index, album in
            playlistTrack(Int64(index + 1), album: album, artwork: solidArtwork(index))
        }
        let playlist = Playlist(name: "Collage", tracks: tracks.reversed() + [playlistTrack(99, album: 99, artwork: nil)])
        #expect(playlist.artworkData == nil)
        let collage = await playlist.warmArtworkCacheIfNeeded()
        #expect(collageQuadrants(collage) == layout.quadrants, "\(layout.albums)")
        #expect(playlist.artworkData == collage)
        #expect(playlist.artworkSignature == "\(playlist.id)-\(tracks.count + 1)-\(tracks.count * (tracks.count + 1) / 2 + 99)")
    }
    let empty = Playlist(name: "Empty", tracks: [playlistTrack(1, album: 1, artwork: nil)])
    #expect(await empty.warmArtworkCacheIfNeeded() == nil)
    let custom = Playlist(name: "Cover", tracks: [playlistTrack(1, album: 1, artwork: solidArtwork(0))], coverArtworkData: Data([7]))
    #expect(await custom.warmArtworkCacheIfNeeded() == Data([7]))
    #expect(custom.artworkData == Data([7]) && custom.artworkSignature == "\(custom.id)-custom")
}

// MARK: - Artists and albums

@Test func artistAndAlbumStoreStringListsAsJSONAndOmitAbsentOnes() throws {
    let artist = Artist(name: "Кино")
    artist.genres = ["Rock", "Post-punk"]
    artist.members = []
    let artistRow = try artist.databaseDictionary
    #expect(artistRow["genres"] == #"["Rock","Post-punk"]"#.databaseValue)
    #expect(artistRow["members"] == "[]".databaseValue)
    #expect(artistRow["websites"] == nil && artistRow["formed_year"] == .null)
    #expect(artistRow["normalized_name"] == ArtistParser.normalizeArtistName("Кино").databaseValue)
    let album = Album(title: "The Group - Blood Type")
    #expect(try album.databaseDictionary["genres"] == nil)
    #expect(album.normalizedTitle == "group blood type")

    let (manager, directory) = try makeTestDatabaseManager()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (loadedArtist, websites, loadedAlbum) = try manager.dbQueue.write { db -> (Artist?, String?, Album?) in
        try artist.insert(db)
        album.genres = ["Rock"]
        try album.insert(db)
        try db.execute(sql: "UPDATE artists SET websites = 'not json' WHERE id = ?", arguments: [artist.id])
        let loaded = try Artist.fetchOne(db, key: artist.id)
        try loaded?.update(db)
        let websites = try String.fetchOne(db, sql: "SELECT websites FROM artists WHERE id = ?", arguments: [artist.id])
        return (loaded, websites, try Album.fetchOne(db, key: album.id))
    }
    #expect(loadedArtist?.genres == ["Rock", "Post-punk"] && loadedArtist?.members == [] && loadedArtist?.websites == nil)
    #expect(websites == "not json")
    #expect(loadedAlbum?.genres == ["Rock"] && loadedAlbum?.title == "The Group - Blood Type")
}

// MARK: - Saved playback state

private func savedState(_ source: PlaylistManager.QueueSource, _ mode: RepeatMode) -> PlaybackState {
    PlaybackState(
        currentTrack: nil, playbackPosition: 3, queue: [], currentQueueIndex: 0, queueSource: source,
        volume: 0.5, isMuted: false, shuffleEnabled: true, repeatMode: mode
    )
}

@Test(arguments: [RepeatMode.off, .one, .all])
func playbackStateStoresRepeatModeAndSourceAsStrings(mode: RepeatMode) throws {
    for (source, raw) in [(PlaylistManager.QueueSource.library, "library"), (.playlist, "playlist")] {
        let data = try JSONEncoder().encode(savedState(source, mode))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["repeatMode"] as? String == mode.rawValue)
        #expect(object["queueSource"] as? String == raw)
        #expect(Set(object.keys) == [
            "version", "playbackPosition", "trackDuration", "queueTrackIds", "currentQueueIndex",
            "queueSource", "volume", "isMuted", "shuffleEnabled", "repeatMode", "savedDate", "appVersion"
        ])
        let decoded = try JSONDecoder().decode(PlaybackState.self, from: data)
        #expect(decoded.repeatModeEnum == mode && decoded.queueSourceEnum == source)
    }
}

@Test func playbackStateDecodesUnknownStringsLenientlyAndRejectsNewerVersions() throws {
    let data = try JSONEncoder().encode(savedState(.playlist, .one))
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["repeatMode"] = "shuffle"
    object["queueSource"] = "folder"
    object["queueTrackPaths"] = ["written/by/older/builds.mp3"]
    let lenient = try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(lenient.repeatModeEnum == .off && lenient.queueSourceEnum == .library)
    object["version"] = PlaybackState.currentVersion + 1
    #expect(throws: PlaybackStateError.incompatibleVersion) {
        try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: object))
    }
    object["version"] = nil
    #expect(try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: object)).version == 0)
}

// MARK: - Equalizer

@Test func equalizerPresetsKeepTheirStoredNamesAndBands() {
    #expect(EqualizerPreset.allCases.map(\.rawValue) == [
        "flat", "acoustic", "classical", "dance", "deep", "electronic", "hiphop", "increasebass", "increasetreble",
        "increasevocals", "jazz", "latin", "loudness", "lounge", "piano", "pop", "rnb", "reducebass",
        "reducetreble", "rock", "smallspeakers", "spokenword", "wow"
    ])
    #expect(EqualizerPreset.allCases.allSatisfy { $0.gains.count == 10 && $0.gains.allSatisfy { (-12...12).contains($0) } })
    #expect(EqualizerPreset.flat.gains == Array(repeating: 0, count: 10))
    #expect(EqualizerPreset.rock.gains == [4, 3, -1, -1, 1, 2, 3, 3, 3, 3])
    #expect(EqualizerPreset.wow.gains == [8, 7, 5, 2, 1, 1, 2, 3, 4, 3])
    #expect(EqualizerPreset.hipHop.displayName == String(localized: "Hip-Hop"))
    #expect(EqualizerFrequency.allCases.map(\.label) == ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"])
}
