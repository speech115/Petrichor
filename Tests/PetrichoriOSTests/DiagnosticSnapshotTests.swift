import Foundation
import Testing
@testable import Petrichor

/// The snapshot is read by people and by the report Worker, so its JSON text
/// is the contract: keys, nulls for unset settings, keys left out when absent,
/// key order and escaping.
struct DiagnosticSnapshotTests {
    private static let library = DiagnosticSnapshot.LibraryFields(
        folderCount: 2, trackCount: 6, artistCount: 3, albumCount: 2, playlistCount: 1,
        totalDurationSec: 3600.7, totalSizeBytes: 123_456_789,
        formats: ["MP3": 3, "flac": 2, "Opus": 1, "aac": 0],
        folderPaths: ["~/Music/A b", "/Volumes/X/y"]
    )

    private static let device = DiagnosticSnapshot.DeviceInfo(
        os: "Version 26.0 (Build 23A)",
        model: SnapshotNullable(nil),
        arch: SnapshotNullable("arm64"),
        processor: SnapshotNullable(nil),
        physicalCores: SnapshotNullable(6),
        logicalCores: SnapshotNullable(nil),
        memory: "8 GB",
        storageTotal: "256 GB",
        storageAvailable: nil
    )

    private static func render(_ name: String, library: DiagnosticSnapshot.LibraryFields?, _ fill: (UserDefaults) -> Void) -> String {
        let suite = "DiagnosticSnapshotTests.\(name)"
        guard let defaults = UserDefaults(suiteName: suite) else { return "" }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        fill(defaults)
        return DiagnosticSnapshot.render(phase: "Test", library: library, defaults: defaults, device: device, uniqueId: "ID-1")
    }

    @Test func everySettingSet() throws {
        let json = Self.render("full", library: Self.library) { defaults in
            for key in ["startAtLogin", "useArtworkColors", "onlineLyricsEnabled", "eqEnabled", "entitySortAscending"] {
                defaults.set(true, forKey: key)
            }
            for key in ["hideDuplicateTracks", "miniPlayerAlwaysOnTop", "tintPlaybackControls", "tintNowPlayingBackground",
                        "artistInfoFetchEnabled", "artistInfoPeriodicRefreshEnabled", "internetRadioEnabled",
                        "stereoWideningEnabled", "playlistSortAscending"] {
                defaults.set(false, forKey: key)
            }
            defaults.set("dark", forKey: "colorMode")
            defaults.set("weekly", forKey: "discoverUpdateInterval")
            defaults.set(50, forKey: "discoverTrackCount")
            defaults.set("Rock", forKey: "eqPreset")
            defaults.set(-1.5, forKey: "preampGain")
            defaults.set([Float(1.5), -2, 0.1], forKey: "customEQGains")
            defaults.set("artists", forKey: "librarySelectedFilterType")
            defaults.set("year", forKey: "albumSortBy")
            defaults.set("large", forKey: "trackTableRowSize")
            defaults.set("{\"a\":\"b/c\"}", forKey: "playlistSortFields")
            defaults.set(["title", "year"], forKey: "trackTableVisibleColumns")
            defaults.set(Date(timeIntervalSince1970: 1_700_000_000), forKey: "LastScanDate")
        }
        let data = try #require(json.data(using: .utf8))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["phase"] as? String == "Test")
        #expect(object?["uniqueId"] as? String == "ID-1")
        #expect(json.contains("\"totalDurationSec\" : 3600"))
        #expect(!json.contains("\"available\""))
        #expect(json.contains("\"customEQGains\""))
        #expect(!json.contains("\"storageAvailable\""))
    }

    @Test func nothingSetAndNoLibrary() {
        let json = Self.render("empty", library: nil) { _ in }
        #expect(json.contains("\"available\" : false"))
        #expect(json.contains("\"lastScanDate\" : null"))
        #expect(json.contains("\"eqPreset\" : null"))
        #expect(json.contains("\"useArtworkColors\" : null"))
        #expect(json.contains("\"model\" : null"))
        #expect(!json.contains("\"customEQGains\""))
    }

    @Test func emptyLibrary() {
        let empty = DiagnosticSnapshot.LibraryFields(
            folderCount: 0, trackCount: 0, artistCount: 0, albumCount: 0, playlistCount: 0,
            totalDurationSec: .nan, totalSizeBytes: 0, formats: [:], folderPaths: []
        )
        let json = Self.render("emptyLibrary", library: empty) { _ in }
        #expect(json.contains("\"totalDurationSec\" : 0"))
        #expect(!json.contains("\"available\""))
    }

    @Test func completeLibraryFieldsPopulatesDatabaseAggregatesOffMainActor() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await database.dbQueue.write { db in
            var track = try insertTestTrack(db, file: "song.mp3", title: "Song", artist: "Artist")
            track.duration = 125.0
            track.fileSize = 4_096
            try track.update(db)
        }

        let inMemory = DiagnosticSnapshot.InMemoryLibraryFields(
            folderCount: 1,
            trackCount: 1,
            artistCount: 1,
            albumCount: 1,
            playlistCount: 0,
            folderPaths: ["~/Music"]
        )
        let completed = DiagnosticSnapshot.completeLibraryFields(inMemory, database: database)
        #expect(completed?.folderCount == 1)
        #expect(completed?.trackCount == 1)
        #expect(completed?.totalDurationSec == 125.0)
        #expect(completed?.totalSizeBytes == 4_096)
        #expect(completed?.formats["mp3"] == 1)
        #expect(DiagnosticSnapshot.completeLibraryFields(nil, database: database) == nil)
        #expect(DiagnosticSnapshot.completeLibraryFields(inMemory, database: nil) == nil)
    }
}

@MainActor
struct FolderAccessConcurrencyTests {
    @MainActor
    private final class Flag {
        var value = false
    }

    @Test func securityScopedStoreRejectsStaleGenerationAndIsolatesSingleFolderRelease() throws {
        let store = SecurityScopedFolderStore()
        let gen0 = store.currentLoadGeneration()
        let folder = Folder(url: FileManager.default.temporaryDirectory, id: 42)
        store.release { $0 == 42 }
        #expect(store.currentLoadGeneration() == gen0)
        #expect(store.advanceLoadGeneration() != gen0)
        #expect(!store.retain(url: folder.url, for: folder, expectedGeneration: gen0))
    }

    @Test func singleFolderRelocationFailureDoesNotBlockSubsequentFolders() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        let bad = directory.appendingPathComponent("Bad", isDirectory: true)
        let badMoved = directory.appendingPathComponent("BadMoved", isDirectory: true)
        let good = directory.appendingPathComponent("Good", isDirectory: true)
        let goodMoved = directory.appendingPathComponent("GoodMoved", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badMoved.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        let badBM = try bad.bookmarkData(options: LibraryPathStore.bookmarkCreationOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
        let goodBM = try good.bookmarkData(options: LibraryPathStore.bookmarkCreationOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
        try await database.dbQueue.write { db in
            try Folder(url: bad).insert(db)
            try db.execute(sql: "UPDATE folders SET bookmark_data = ? WHERE id = ?", arguments: [badBM, db.lastInsertedRowID])
            try Folder(url: good).insert(db)
            try db.execute(sql: "UPDATE folders SET bookmark_data = ? WHERE id = ?", arguments: [goodBM, db.lastInsertedRowID])
        }
        try FileManager.default.moveItem(at: bad, to: badMoved)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: badMoved.path)
        try FileManager.default.moveItem(at: good, to: goodMoved)

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        await library.awaitFolderAccessResolution()
        #expect(library.folders.map(\.name) == ["Bad", "GoodMoved"])
        #expect(database.getAllFolders().map(\.name) == ["Bad", "GoodMoved"])
    }

    @Test func prepareFolderForScanningWaitsForRelocationAndPostsChangeNotification() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = directory.appendingPathComponent("Old", isDirectory: true)
        let new = directory.appendingPathComponent("New", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let bookmark = try old.bookmarkData(
            options: LibraryPathStore.bookmarkCreationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try await database.dbQueue.write { db in
            try Folder(url: old).insert(db)
            try db.execute(
                sql: "UPDATE folders SET bookmark_data = ? WHERE id = ?",
                arguments: [bookmark, db.lastInsertedRowID]
            )
        }
        let stored = try #require(database.getAllFolders().first)
        try FileManager.default.moveItem(at: old, to: new)

        let sawDataDidChange = Flag()
        let token = NotificationCenter.default.addObserver(forName: .libraryDataDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sawDataDidChange.value = true }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let prepared = try await library.prepareFolderForScanning(stored)
        #expect(prepared.name == "New" && library.libraryRevision >= 2 && sawDataDidChange.value)
    }
}

#if os(iOS)
@MainActor
struct ForegroundReconciliationCooldownTests {
    @MainActor
    private final class State {
        var clock: ContinuousClock.Instant = .now
        var calls = 0
        var startedGate: CheckedContinuation<Void, Never>?
        var resumeGate: CheckedContinuation<Void, Never>?
        var followUpEntered = false
    }

    @Test func transientForegroundReturnsAreDebouncedFromCompletionAndActiveScanCoalesces() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)
        let state = State()
        let now: @Sendable () -> ContinuousClock.Instant = { MainActor.assumeIsolated { state.clock } }

        // First call runs and takes 45s; cooldown is measured from completion, not start.
        let first = try await library.reconcileAfterForegroundIfNeeded(now: now) {
            state.calls += 1
            state.clock = state.clock.advanced(by: .seconds(45))
        }
        #expect(first && state.calls == 1)
        #expect(!library.shouldReconcileAfterForeground(now: state.clock.advanced(by: .seconds(5))))
        let withinCooldown = try await library.reconcileAfterForegroundIfNeeded(
            now: { MainActor.assumeIsolated { state.clock.advanced(by: .seconds(5)) } }
        ) { state.calls += 1 }
        #expect(!withinCooldown && state.calls == 1)

        // After 30s from completion, foreground return runs again.
        state.clock = state.clock.advanced(by: .seconds(30))
        #expect(library.shouldReconcileAfterForeground(now: state.clock))
        let afterCooldown = try await library.reconcileAfterForegroundIfNeeded(now: now) { state.calls += 1 }
        #expect(afterCooldown && state.calls == 2)

        // Active-scan coalescing: a foreground return arriving mid-scan is NOT dropped (I-5.2).
        let activeScan = Task {
            try await library.reconcileAfterForegroundIfNeeded(cooldown: .zero, now: now) {
                state.calls += 1
                state.startedGate?.resume()
                state.startedGate = nil
                await withCheckedContinuation { state.resumeGate = $0 }
            }
        }
        await withCheckedContinuation { state.startedGate = $0 }
        let followUp = Task {
            state.followUpEntered = true
            return try await library.reconcileAfterForegroundIfNeeded(now: now) { state.calls += 1 }
        }
        while !state.followUpEntered { await Task.yield() }
        state.resumeGate?.resume()
        _ = try await (activeScan.value, followUp.value)
        #expect(state.calls == 4)
    }
}
#endif
