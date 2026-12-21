import Foundation
import GRDB
import Testing
@testable import Petrichor

/// One track of the Home fixture. `artists` are its canonical artist
/// rows; the first also stands as the album artist.
private struct HomeRow {
    let title: String
    let artists: [String]
    var album = "Unknown Album"
    var plays = 0
    var playedDaysAgo: Double?
    var addedDaysAgo: Double = 0
    var favorite = false
}

/// What `LibraryManager` hands screens from the database: the folders a load
/// publishes, the Home shelves, and the merge menu with its candidates.
@MainActor
@Suite(.serialized)
struct LibraryManagerQueryTests {
    private nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeLibrary() throws -> (library: LibraryManager, directory: URL) {
        let (database, directory) = try makeTestDatabaseManager()
        return (LibraryManager(databaseManager: database, deferLaunchWork: true), directory)
    }

    private nonisolated static func date(daysAgo days: Double) -> Date {
        now.addingTimeInterval(-days * 86_400)
    }

    private nonisolated static func insert(_ row: HomeRow, into db: Database, using database: DatabaseManager) throws -> Int64? {
        var track = try insertTestTrack(
            db,
            file: "\(row.title).mp3",
            title: row.title,
            artist: row.artists.joined(separator: " feat. "),
            album: row.album,
            albumArtist: row.artists[0],
            playCount: row.plays
        )
        track.lastPlayedDate = row.playedDaysAgo.map { date(daysAgo: $0) }
        track.dateAdded = date(daysAgo: row.addedDaysAgo)
        track.isFavorite = row.favorite
        try database.processTrackAlbum(&track, in: db)
        try track.update(db)
        let trackId = try #require(track.trackId)
        for (position, name) in row.artists.enumerated() {
            let artistId = try #require(try database.findOrCreateArtist(name, in: db).id)
            try TrackArtist(trackId: trackId, artistId: artistId, position: position).insert(db)
        }
        return track.albumId
    }

    // MARK: - Folders

    @Test func loadPublishesEveryFolderRowWhetherOrNotItIsOnDisk() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let present = directory.appendingPathComponent("Present", isDirectory: true)
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)
        let missing = directory.appendingPathComponent("Missing", isDirectory: true)
        try await database.dbQueue.write { db in
            try Folder(url: present).insert(db)
            try Folder(url: missing).insert(db)
        }

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)

        #expect(library.folders.map(\.name) == ["Missing", "Present"])
        #expect(library.folders.map(\.id) == database.getAllFolders().map(\.id))
        await library.folderAccessResolutionTask?.value
        // A folder on disk that has no bookmark gets one; a missing folder is kept as it is.
        #expect(library.folders.map { $0.bookmarkData != nil } == [false, true])
        #expect(library.libraryRevision == 1)
        #expect(library.tracks.isEmpty)
    }

    /// A folder row as the Mac stores one: with the bookmark the picker made.
    private func insertBookmarkedFolder(at url: URL, in database: DatabaseManager) async throws -> Folder {
        let bookmark = try url.bookmarkData(
            options: LibraryPathStore.bookmarkCreationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try await database.dbQueue.write { db in
            try Folder(url: url).insert(db)
            try db.execute(
                sql: "UPDATE folders SET bookmark_data = ? WHERE id = ?",
                arguments: [bookmark, db.lastInsertedRowID]
            )
        }
        return try #require(database.getAllFolders().first)
    }

    @Test func loadKeepsAFolderWhoseBookmarkStillPointsAtItsPath() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = directory.appendingPathComponent("Kept", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let stored = try await insertBookmarkedFolder(at: kept, in: database)

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)

        #expect(library.folders.map(\.name) == ["Kept"])
        #expect(library.folders.first?.bookmarkData == stored.bookmarkData)
        #expect(database.getAllFolders().map(\.name) == ["Kept"])
    }

    @Test func loadFollowsAFolderBookmarkToItsNewPath() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let stored = try await insertBookmarkedFolder(at: old, in: database)
        try FileManager.default.moveItem(at: old, to: directory.appendingPathComponent("New", isDirectory: true))

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        await library.folderAccessResolutionTask?.value

        #expect(library.folders.map(\.name) == ["New"])
        #expect(library.folders.map(\.id) == [stored.id])
        #expect(database.getAllFolders().map(\.name) == ["New"])
        #expect(library.libraryRevision >= 2)
    }

    @Test func loadKeepsTheOldRowWhenTheRenamedFolderCannotBeRead() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        let new = directory.appendingPathComponent("New", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let old = directory.appendingPathComponent("Old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        _ = try await insertBookmarkedFolder(at: old, in: database)
        try FileManager.default.moveItem(at: old, to: new)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: new.path)

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        await library.awaitFolderAccessResolution()

        #expect(library.folders.map(\.name) == ["Old"])
        #expect(database.getAllFolders().map(\.name) == ["Old"])
    }

    @Test func prepareForScanningFollowsARenameAndUpdatesTheRow() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let stored = try await insertBookmarkedFolder(at: old, in: database)
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        try FileManager.default.moveItem(at: old, to: directory.appendingPathComponent("New", isDirectory: true))

        let prepared = try await library.prepareFolderForScanning(stored)

        #expect(prepared.name == "New")
        #expect(prepared.id == stored.id)
        #expect(library.folders.map(\.name) == ["New"])
        #expect(database.getAllFolders().map(\.name) == ["New"])
        await #expect(throws: (any Error).self) {
            try await library.prepareFolderForScanning(Folder(url: old, id: stored.id))
        }
    }

    // MARK: - Refresh

    @Test func folderChangeIsJudgedByTimestampThenContentHash() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-change-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([0xFF, 0xFB, 0x90, 0x00]).write(to: directory.appendingPathComponent("a.mp3"))
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let modified = try #require(attributes[.modificationDate] as? Date)
        let hash = try #require(await FilesystemUtils.computeFolderHash(for: directory))

        func scanned(_ url: URL = directory, updated: Date = modified, hash: String?) -> Folder {
            var folder = Folder(url: url)
            folder.dateUpdated = updated
            folder.shasumHash = hash
            return folder
        }
        #expect(await LibraryManager.folderChanged(scanned(updated: .distantPast, hash: hash)))
        #expect(await LibraryManager.folderChanged(scanned(hash: nil)))
        #expect(await LibraryManager.folderChanged(scanned(hash: "stale")))
        #expect(await !LibraryManager.folderChanged(scanned(hash: hash)))
        #expect(await LibraryManager.folderChanged(scanned(directory.appendingPathComponent("gone"), hash: hash)))
    }

    // MARK: - Discover

    @Test func discoverDrawKeepsTheSavedSelectionUntilNoneOfItIsActive() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await database.dbQueue.write { db in
            for index in 1...6 {
                try insertTestTrack(db, file: "d\(index).mp3", title: "D\(index)", artist: "Artist \(index)",
                                    album: "Album \(index)")
            }
        }
        let now = Date()
        func draw(saved: [Int64]?, previous: [Int64] = []) -> (tracks: [Track], drewFresh: Bool) {
            DiscoverDraw(savedIDs: saved, previousIDs: previous, lastUpdated: now, count: 4, populateArtwork: false, now: now)
                .read(from: database)
        }
        func shownIDs() throws -> Set<Int64> {
            try Set(database.dbQueue.read { db in
                try Int64.fetchAll(db, sql: "SELECT track_id FROM discover_exposure WHERE last_shown_at IS NOT NULL")
            })
        }

        let fresh = draw(saved: nil)
        let drawn = fresh.tracks.compactMap(\.trackId)
        #expect(fresh.drewFresh)
        #expect(!drawn.isEmpty)
        #expect(try shownIDs() == Set(drawn))

        let kept = draw(saved: drawn, previous: drawn)
        #expect(!kept.drewFresh)
        #expect(kept.tracks.compactMap(\.trackId) == drawn)

        let redrawn = draw(saved: [999_999], previous: [999_999])
        #expect(redrawn.drewFresh)
        #expect(!redrawn.tracks.isEmpty)
        #expect(try shownIDs().isSuperset(of: redrawn.tracks.compactMap(\.trackId)))
    }

    // MARK: - Home

    @Test func homeShelvesRankAlbumsAndArtistsFromLibraryRows() async throws {
        let (library, directory) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = library.databaseManager
        let rows = [
            HomeRow(title: "One A", artists: ["Band"], album: "LP One", plays: 5, playedDaysAgo: 30, addedDaysAgo: 100),
            HomeRow(title: "One B", artists: ["Band"], album: "LP One", plays: 3, playedDaysAgo: 20, addedDaysAgo: 100),
            HomeRow(title: "One C", artists: ["Band"], album: "LP One", addedDaysAgo: 100),
            HomeRow(title: "Two A", artists: ["Solo", "Guest"], album: "LP Two", plays: 1, playedDaysAgo: 1,
                    addedDaysAgo: 5, favorite: true),
            HomeRow(title: "Three A", artists: ["Band"], album: "LP Three", addedDaysAgo: 50),
            HomeRow(title: "Loose", artists: ["Loner"], plays: 2, playedDaysAgo: 40, addedDaysAgo: 10),
        ]
        let albumIds = try await database.dbQueue.write { db in
            try rows.map { try Self.insert($0, into: db, using: database) }
        }
        let lpOne = try #require(albumIds[0])
        let lpTwo = try #require(albumIds[3])
        let lpThree = try #require(albumIds[4])

        let feed = library.homeFeedAlbumsAndArtists(
            excludingFromHeavy: [],
            trackCountsByAlbumID: [lpOne: 42],
            now: Self.now
        )

        #expect(feed.heavyRotation.map(\.albumId) == [lpOne, lpTwo])
        #expect(feed.heavyRotation.map(\.name) == ["LP One", "LP Two"])
        // The entity cache's count wins; albums it lacks count their rows.
        #expect(feed.heavyRotation.map(\.trackCount) == [42, 1])
        #expect(feed.heavyRotation.map(\.artistName) == ["Band", "Solo"])
        #expect(feed.recentlyAdded.map(\.albumId) == [lpTwo, lpThree, lpOne])
        #expect(feed.recentlyAdded.map(\.trackCount) == [1, 1, 42])
        #expect(feed.rediscover.map(\.albumId) == [lpOne])
        // "Solo feat. Guest" counts for both of its canonical artists.
        #expect(feed.artists.map(\.name) == ["Band", "Guest", "Solo", "Loner"])
        #expect(feed.artists.map(\.trackCount) == [4, 1, 1, 1])

        let excluding = library.homeFeedAlbumsAndArtists(
            excludingFromHeavy: [lpOne],
            trackCountsByAlbumID: [:],
            now: Self.now
        )
        #expect(excluding.heavyRotation.map(\.albumId) == [lpTwo])
        #expect(excluding.rediscover.isEmpty)
        #expect(excluding.recentlyAdded.map(\.trackCount) == [1, 1, 3])
    }

    @Test func homeShelvesAreEmptyForAnEmptyLibrary() throws {
        let (library, directory) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }

        let feed = library.homeFeedAlbumsAndArtists(excludingFromHeavy: [], trackCountsByAlbumID: [:])

        #expect(feed.heavyRotation.isEmpty)
        #expect(feed.recentlyAdded.isEmpty)
        #expect(feed.rediscover.isEmpty)
        #expect(feed.artists.isEmpty)
    }

    // MARK: - Merge

    @Test func mergeMenuOffersOnlyNamedMergeableEntities() throws {
        let (library, directory) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(library.contextMenuItems(filterType: .genres, filterValue: "Rock").isEmpty)
        #expect(library.contextMenuItems(filterType: .artists, filterValue: "Unknown Artist").isEmpty)

        let items = library.contextMenuItems(filterType: .albums, filterValue: "LP", albumId: 7)
        #expect(items.count == 1)
        guard case .button(let title, _, _, let action)? = items.first else {
            Issue.record("expected the merge button")
            return
        }
        #expect(title == String(localized: "Merge with..."))
        action()
        #expect(library.pendingMergeRequest?.kind == .album)
        #expect(library.pendingMergeRequest?.name == "LP")
        #expect(library.pendingMergeRequest?.albumId == 7)

        guard case .button(_, _, _, let artistAction)? = library
            .contextMenuItems(filterType: .composers, filterValue: "Comp", albumId: 7).first else {
            Issue.record("expected the merge button")
            return
        }
        artistAction()
        #expect(library.pendingMergeRequest?.kind == .composer)
        #expect(library.pendingMergeRequest?.albumId == nil)
    }

    @Test func mergeCandidatesListTheOtherEntitiesOfTheSameKind() async throws {
        let (library, directory) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = library.databaseManager
        let tracks = [
            ("a1", "Alpha", "Comp One", "LP One"),
            ("a2", "Alpha", "Comp One", "LP One"),
            ("b1", "Beta", "Comp Two", "LP Two"),
            ("u1", "Unknown Artist", "Unknown Composer", "Unknown Album"),
        ]
        let albumIds = try await database.dbQueue.write { db in
            let ids = try tracks.map { file, artist, composer, album in
                var track = try insertTestTrack(db, file: "\(file).mp3", title: file, artist: artist, album: album,
                                                composer: composer)
                try database.processTrackAlbum(&track, in: db)
                try track.update(db)
                try database.processTrackArtists(track, in: db)
                return track.albumId
            }
            try database.updateEntityStats(in: db)
            return ids
        }
        let lpOne = try #require(albumIds[0])
        let lpTwo = try #require(albumIds[2])

        func names(_ kind: MergeRequest.Kind, _ name: String) -> [String] {
            library.mergeCandidates(for: MergeRequest(kind: kind, name: name), winnerAlbumId: nil).map(\.name)
        }
        #expect(library.mergeCandidates(for: MergeRequest(kind: .artist, name: "Alpha"), winnerAlbumId: nil) == [
            MergeCandidate(id: "artist:Beta", name: "Beta", subtitle: nil, trackCount: 1, artistName: "Beta", albumId: nil),
        ])
        #expect(names(.artist, "Beta") == ["Alpha"])
        #expect(names(.composer, "Comp One") == ["Comp Two"])
        #expect(names(.albumArtist, "Beta") == ["Alpha"])

        let albums = library.mergeCandidates(
            for: MergeRequest(kind: .album, name: "LP One", albumId: lpOne),
            winnerAlbumId: lpOne
        )
        #expect(albums.map(\.id) == ["album:\(lpTwo)"] && albums.map(\.name) == ["LP Two"])
        #expect(albums.map(\.trackCount) == [1] && albums.map(\.albumId) == [lpTwo])
        #expect(albums.map(\.subtitle) == ["Beta"] && albums.map(\.artistName) == [nil])
        #expect(library.albumWinnerId(for: MergeRequest(kind: .album, name: "LP One")) == lpOne)
    }
}
