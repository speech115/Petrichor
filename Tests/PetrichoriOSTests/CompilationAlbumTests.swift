import Foundation
import GRDB
import Testing
@testable import Petrichor

/// Tracks of one release in one folder share an album; unrelated releases that
/// only share a title do not.
@Suite(.serialized)
struct CompilationAlbumTests {
    private struct TaggedFile {
        let file: String
        let artist: String
        let album: String
        let albumArtist: String?
        let year: String
    }

    @Test func compilationTracksInOneFolderShareOneAlbum() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await manager.dbQueue.write { db throws in
            for (file, artist) in [("Hits/1.mp3", "Кино"), ("Hits/2.mp3", "Сплин"), ("Hits/3.mp3", "Кино")] {
                var track = try insertTestTrack(db, file: file, title: file, artist: artist, album: "Хиты")
                try manager.processTrackArtists(track, in: db)
                try manager.processTrackAlbum(&track, in: db)
                try track.update(db)
            }
            #expect(try Int64.fetchSet(db, sql: "SELECT DISTINCT album_id FROM tracks").count == 2)
        }

        try await manager.normalizeCompilationAlbums()

        try await manager.dbQueue.read { db throws in
            let albumIds = try Int64.fetchSet(db, sql: "SELECT DISTINCT album_id FROM tracks")
            #expect(albumIds.count == 1)
            let albumId = try #require(albumIds.first)
            #expect(try albumArtistRows(albumId: albumId, in: db) == ["primary:Various Artists", "featured:Кино", "featured:Сплин"])
        }
    }

    /// A folder that mixes releases ("Liked Songs") holds unrelated albums that
    /// happen to share a title. Different album artists and years tell them apart.
    @Test func sameTitledReleasesInAMixedFolderStayApart() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await insertAlbumTracks(manager, [
            TaggedFile(file: "Liked/1.mp3", artist: "Alex Baker", album: "Clocks", albumArtist: "Alex Baker", year: "2023-05-01"),
            TaggedFile(file: "Liked/2.mp3", artist: "Ian Storm", album: "Clocks", albumArtist: "Ian Storm", year: "2020"),
            TaggedFile(file: "Liked/3.mp3", artist: "Aminé", album: "Spider-Verse", albumArtist: "Aminé", year: "2018"),
            TaggedFile(file: "Liked/4.mp3", artist: "Post Malone", album: "Spider-Verse", albumArtist: "Post Malone", year: "2018-12-14"),
            TaggedFile(file: "Liked/5.mp3", artist: "Dan Croll", album: "GTA V", albumArtist: "Dan Croll", year: "2012"),
            TaggedFile(file: "Liked/6.mp3", artist: "Tangerine Dream", album: "GTA V", albumArtist: nil, year: "2013")
        ])
        try await manager.normalizeCompilationAlbums()

        let albums = try await albumIdsByFile(manager)
        #expect(albums["1.mp3"] != albums["2.mp3"])
        #expect(albums["3.mp3"] == albums["4.mp3"])
        #expect(albums["5.mp3"] == albums["6.mp3"])
    }

    /// A folder that holds a single title is a compilation even when its tracks
    /// carry their own artists and original release years.
    @Test func dedicatedFolderIsOneAlbumWhateverItsYears() async throws {
        let (manager, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await insertAlbumTracks(manager, [
            TaggedFile(file: "Hits/1.mp3", artist: "Кино", album: "Хиты", albumArtist: "Кино", year: "1988"),
            TaggedFile(file: "Hits/2.mp3", artist: "Сплин", album: "Хиты", albumArtist: "Сплин", year: "1998")
        ])
        try await manager.normalizeCompilationAlbums()

        let albums = try await albumIdsByFile(manager)
        #expect(albums["1.mp3"] == albums["2.mp3"])
    }

    private func insertAlbumTracks(
        _ manager: DatabaseManager,
        _ rows: [TaggedFile]
    ) async throws {
        try await manager.dbQueue.write { db throws in
            for row in rows {
                var track = try insertTestTrack(
                    db, file: row.file, title: row.file, artist: row.artist, album: row.album, albumArtist: row.albumArtist
                )
                track.year = row.year
                try manager.processTrackArtists(track, in: db)
                try manager.processTrackAlbum(&track, in: db)
                try track.update(db)
            }
        }
    }

    private func albumIdsByFile(_ manager: DatabaseManager) async throws -> [String: Int64] {
        try await manager.dbQueue.read { db throws in
            try Track.fetchAll(db).reduce(into: [:]) { $0[$1.filename] = $1.albumId }
        }
    }
}
