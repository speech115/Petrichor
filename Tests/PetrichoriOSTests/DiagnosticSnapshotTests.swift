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

#if os(iOS)
@MainActor
struct ForegroundReconciliationCooldownTests {
    @Test func transientForegroundReturnsAreDebouncedBy30Seconds() async throws {
        let (database, directory) = try makeTestDatabaseManager()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryManager(databaseManager: database, deferLaunchWork: true)

        let folderURL = LibraryPathStore.libraryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        try await database.dbQueue.write { db in
            try Folder(url: folderURL).insert(db)
        }

        let t0 = ContinuousClock.now
        #expect(try await library.reconcileAfterForegroundIfNeeded(now: t0))
        #expect(try await !library.reconcileAfterForegroundIfNeeded(now: t0.advanced(by: .seconds(5))))
        #expect(try await library.reconcileAfterForegroundIfNeeded(now: t0.advanced(by: .seconds(30))))
    }
}
#endif
