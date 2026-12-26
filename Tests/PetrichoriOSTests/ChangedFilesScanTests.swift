import Foundation
import GRDB
import Testing
@testable import Petrichor

private func insertTracks(_ tracks: [(path: String, modified: Date)], into databaseManager: DatabaseManager) async throws {
    try await databaseManager.dbQueue.write { db in
        try db.execute(
            sql: "INSERT INTO folders (name, path, date_added, date_updated) VALUES ('Test', 'test-root', ?, ?)",
            arguments: [Date(), Date()]
        )
        for (path, modified) in tracks {
            try db.execute(
                sql: """
                    INSERT INTO tracks (folder_id, path, filename, date_added, date_modified)
                    VALUES (1, ?, ?, ?, ?)
                    """,
                arguments: [path, (path as NSString).lastPathComponent, Date(), modified]
            )
        }
    }
}

/// Seam test «сборка библиотеки из папки»: the cheap check that decides
/// whether launch reconciliation runs a full scan. Only a new audio file or a
/// changed mtime counts; hidden entries, other extensions and files gone from
/// disk (ADR-0001) do not.
@Test func changedLibraryFilesAreOnlyNewOrModifiedAudio() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-differ-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let album = root.appendingPathComponent("Альбом", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    let track = album.appendingPathComponent("Ёлка.mp3")
    try Data([1]).write(to: track)

    let databaseManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
    let mtime = try #require(
        try FileManager.default.attributesOfItem(atPath: track.path)[.modificationDate] as? Date
    )
    try await insertTracks([("Альбом/Ёлка.mp3", mtime), ("Gone.mp3", .distantPast)], into: databaseManager)

    func changedNames() async -> [String]? {
        await databaseManager.changedLibraryFiles(in: root)?.map(\.lastPathComponent)
    }

    // Unchanged library, plus entries the check must ignore.
    try Data([2]).write(to: root.appendingPathComponent("notes.txt"))
    try Data([3]).write(to: root.appendingPathComponent(".hidden.mp3"))
    let hiddenFolder = root.appendingPathComponent(".cache", isDirectory: true)
    try FileManager.default.createDirectory(at: hiddenFolder, withIntermediateDirectories: true)
    try Data([4]).write(to: hiddenFolder.appendingPathComponent("inside.mp3"))
    #expect(await changedNames()?.isEmpty == true)

    // A changed mtime needs a scan.
    try FileManager.default.setAttributes(
        [.modificationDate: mtime.addingTimeInterval(60)],
        ofItemAtPath: track.path
    )
    #expect(await changedNames() == ["Ёлка.mp3"])
    try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: track.path)
    #expect(await changedNames()?.isEmpty == true)

    // So does a new audio file.
    try Data([5]).write(to: album.appendingPathComponent("New.mp3"))
    #expect(await changedNames() == ["New.mp3"])
}

/// A new file is added on its own: the files already in the library are not
/// read again, and only the counts it touches are written.
@Test func scanChangedFilesAddsOnlyTheGivenFiles() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-incremental-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    MetadataEngine.readerOverride = TestMetadataReader.shared
    func addFile(artist: String, title: String) throws -> URL {
        let file = root.appendingPathComponent("\(artist) - \(title).mp3")
        try FileManager.default.moveItem(at: try makeSilentMP3(artist: artist, title: title, album: artist), to: file)
        TestMetadataReader.shared.setOverride(for: file, artist: artist, title: title, album: artist)
        return file
    }
    _ = try addFile(artist: "SALUKI", title: "MATHS")
    let untouched = try addFile(artist: "Moderat", title: "A New Error")

    let databaseManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
    let folder = try #require(try await databaseManager.addFoldersAsync([root], bookmarkDataMap: [:]).first)
    try await databaseManager.dbQueue.write { db in
        try db.execute(sql: "UPDATE artists SET updated_at = '2000-01-01 00:00:00.000'")
    }

    // Neither the changed metadata nor the unlisted file may be picked up.
    TestMetadataReader.shared.setOverride(for: untouched, artist: "Moderat", title: "Reread", album: "Moderat")
    _ = try addFile(artist: "Yanni", title: "Not Listed")
    let new = try addFile(artist: "SALUKI", title: "Лёд")
    try await databaseManager.scanChangedFiles([new], in: folder)

    let (titles, counts, rewritten) = try await databaseManager.dbQueue.read { db in
        (
            try String.fetchSet(db, sql: "SELECT title FROM tracks"),
            try Row.fetchAll(db, sql: "SELECT name, total_tracks FROM artists")
                .reduce(into: [String: Int]()) { $0[$1["name"]] = $1["total_tracks"] },
            try String.fetchSet(db, sql: "SELECT name FROM artists WHERE updated_at > '2001-01-01'")
        )
    }
    #expect(titles == ["MATHS", "A New Error", "Лёд"])
    #expect(counts == ["SALUKI": 2, "Moderat": 1])
    #expect(rewritten == ["SALUKI"])
}
