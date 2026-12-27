import Foundation

enum DiagnosticSnapshot {
    struct InMemoryLibraryFields: Sendable {
        let folderCount: Int
        let trackCount: Int
        let artistCount: Int
        let albumCount: Int
        let playlistCount: Int
        let folderPaths: [String]
    }

    /// Captures only the `@MainActor`-isolated in-memory library/playlist
    /// counters without running any SQLite queries on the main actor.
    @MainActor
    static func captureInMemoryLibraryFields() -> InMemoryLibraryFields? {
        guard let coordinator = AppCoordinator.shared else { return nil }
        let lm = coordinator.libraryManager
        return InMemoryLibraryFields(
            folderCount: lm.folders.count,
            trackCount: lm.totalTrackCount,
            artistCount: lm.artistCount,
            albumCount: lm.albumCount,
            playlistCount: coordinator.playlistManager.playlists.count,
            folderPaths: lm.folders.map { ($0.url.path as NSString).abbreviatingWithTildeInPath }
        )
    }

    /// Completes `InMemoryLibraryFields` with the database aggregates off `@MainActor`.
    nonisolated static func completeLibraryFields(
        _ inMemory: InMemoryLibraryFields?,
        database: DatabaseManager?
    ) -> LibraryFields? {
        guard let inMemory, let database else { return nil }
        return LibraryFields(
            folderCount: inMemory.folderCount,
            trackCount: inMemory.trackCount,
            artistCount: inMemory.artistCount,
            albumCount: inMemory.albumCount,
            playlistCount: inMemory.playlistCount,
            totalDurationSec: database.getTotalDuration(),
            totalSizeBytes: database.getTotalFileSize(),
            formats: database.getTrackCountsByFormat(),
            folderPaths: inMemory.folderPaths
        )
    }

    /// Captures the `@MainActor`-isolated library/playlist counters and database
    /// aggregates synchronously (used by interactive report preview/submit).
    @MainActor
    static func captureLibraryFields() -> LibraryFields? {
        completeLibraryFields(
            captureInMemoryLibraryFields(),
            database: AppCoordinator.shared?.libraryManager.databaseManager
        )
    }

    /// Writes a single-entry snapshot of the current user settings, library
    /// statistics, app/OS info, and device hardware to the log file as
    /// pretty-printed JSON.
    static func write(phase: String, library: LibraryFields?) {
        Logger.diagnostic(
            header: "DIAGNOSTIC SNAPSHOT (\(phase))",
            body: serialize(payload(phase: phase, library: library))
        )
    }

    nonisolated static func write(
        phase: String,
        inMemoryLibrary: InMemoryLibraryFields?,
        database: DatabaseManager?
    ) {
        write(phase: phase, library: completeLibraryFields(inMemoryLibrary, database: database))
    }

    static func render(
        phase: String,
        library: LibraryFields?,
        defaults: UserDefaults,
        device: DeviceInfo,
        uniqueId: String
    ) -> String {
        serialize(payload(phase: phase, library: library, defaults: defaults, deviceOverride: device, uniqueId: uniqueId))
    }

    static func payload(
        phase: String,
        library: LibraryFields?,
        defaults: UserDefaults = .standard,
        deviceOverride: DeviceInfo? = nil,
        uniqueId: String? = nil
    ) -> Payload {
        Payload(
            phase: phase,
            uniqueId: uniqueId ?? uniqueInstallationId(),
            app: Payload.AppSection(
                name: AppInfo.name,
                version: AppInfo.versionWithBuild,
                bundleId: AppInfo.bundleIdentifier,
                build: AppInfo.isDebugBuild ? "debug" : "release",
                locale: Locale.current.identifier
            ),
            device: deviceOverride ?? currentDeviceInfo(),
            library: makeLibrarySection(library, defaults: defaults),
            settings: makeSettingsSection(defaults: defaults),
            equalizer: makeEqualizerSection(defaults: defaults),
            others: makeOthersSection(defaults: defaults)
        )
    }

    @MainActor
    static func prettyJSON(phase: String) -> String {
        serialize(payload(phase: phase, library: captureLibraryFields()))
    }

    /// Stable, anonymous installation id. Exposed so a report can carry it even
    /// when the user opts out of the full diagnostic snapshot.
    static var installationId: String { uniqueInstallationId() }

    private static func currentDeviceInfo() -> DeviceInfo {
        let vals = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        )
        return DeviceInfo(
            os: ProcessInfo.processInfo.operatingSystemVersionString,
            model: SnapshotNullable(AppInfo.sysctlString("hw.model")),
            arch: SnapshotNullable(AppInfo.sysctlString("hw.machine")),
            processor: SnapshotNullable(AppInfo.sysctlString("machdep.cpu.brand_string")),
            physicalCores: SnapshotNullable(sysctlInt32("hw.physicalcpu")),
            logicalCores: SnapshotNullable(sysctlInt32("hw.logicalcpu")),
            memory: bytes(Int64(clamping: ProcessInfo.processInfo.physicalMemory), style: .memory),
            storageTotal: vals?.volumeTotalCapacity.map { bytes(Int64($0)) },
            storageAvailable: vals?.volumeAvailableCapacity.map { bytes(Int64($0)) }
        )
    }

    private static func makeLibrarySection(_ library: LibraryFields?, defaults: UserDefaults) -> Payload.LibrarySection {
        let lastScan = (defaults.object(forKey: "LastScanDate") as? Date)
            .map { ISO8601DateFormatter().string(from: $0) }
        if let library {
            return Payload.LibrarySection(
                available: nil,
                folderCount: library.folderCount,
                trackCount: library.trackCount,
                artistCount: library.artistCount,
                albumCount: library.albumCount,
                playlistCount: library.playlistCount,
                totalDurationSec: HelperUtils.sanitizedWholeDuration(library.totalDurationSec),
                totalSize: bytes(library.totalSizeBytes),
                formats: library.formats,
                folders: library.folderPaths,
                lastScanDate: SnapshotNullable(lastScan)
            )
        }
        return Payload.LibrarySection(
            available: false,
            folderCount: nil,
            trackCount: nil,
            artistCount: nil,
            albumCount: nil,
            playlistCount: nil,
            totalDurationSec: nil,
            totalSize: nil,
            formats: nil,
            folders: nil,
            lastScanDate: SnapshotNullable(lastScan)
        )
    }

    private static func makeSettingsSection(defaults: UserDefaults) -> Payload.SettingsSection {
        Payload.SettingsSection(
            general: .init(
                startAtLogin: defaults.nullableBool("startAtLogin"),
                hideDuplicateTracks: defaults.nullableBool("hideDuplicateTracks")
            ),
            appearance: .init(
                miniPlayerAlwaysOnTop: defaults.nullableBool("miniPlayerAlwaysOnTop"),
                colorMode: defaults.nullableString("colorMode"),
                useArtworkColors: defaults.nullableBool("useArtworkColors"),
                tintPlaybackControls: defaults.nullableBool("tintPlaybackControls"),
                tintNowPlayingBackground: defaults.nullableBool("tintNowPlayingBackground")
            ),
            library: .init(
                discoverUpdateInterval: defaults.nullableString("discoverUpdateInterval"),
                discoverTrackCount: defaults.nullableInt("discoverTrackCount")
            ),
            integrations: .init(
                onlineLyricsEnabled: defaults.nullableBool("onlineLyricsEnabled"),
                artistInfoFetchEnabled: defaults.nullableBool("artistInfoFetchEnabled"),
                artistInfoPeriodicRefreshEnabled: defaults.nullableBool("artistInfoPeriodicRefreshEnabled"),
                internetRadioEnabled: defaults.nullableBool("internetRadioEnabled")
            )
        )
    }

    private static func makeEqualizerSection(defaults: UserDefaults) -> Payload.EqualizerSection {
        let gains = (defaults.array(forKey: "customEQGains") as? [Float])?.map { Double($0) }
        return Payload.EqualizerSection(
            eqEnabled: defaults.nullableBool("eqEnabled"),
            eqPreset: defaults.nullableString("eqPreset"),
            preampGain: defaults.nullableDouble("preampGain"),
            stereoWideningEnabled: defaults.nullableBool("stereoWideningEnabled"),
            customEQGains: gains
        )
    }

    private static func makeOthersSection(defaults: UserDefaults) -> Payload.OthersSection {
        Payload.OthersSection(
            librarySelectedFilterType: defaults.nullableString("librarySelectedFilterType"),
            albumSortBy: defaults.nullableString("albumSortBy"),
            trackTableRowSize: defaults.nullableString("trackTableRowSize"),
            entitySortAscending: defaults.nullableBool("entitySortAscending"),
            playlistSortAscending: defaults.nullableBool("playlistSortAscending"),
            playlistSortFields: defaults.nullableString("playlistSortFields"),
            trackColumns: trackColumns(from: defaults)
        )
    }

    private static func bytes(_ count: Int64, style: ByteCountFormatter.CountStyle = .file) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: style)
    }

    private static func serialize(_ payload: Payload) -> String {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            return String(data: data, encoding: .utf8) ?? "{}"
        } catch {
            return "{\"error\": \"failed to serialize diagnostic snapshot: \(error)\"}"
        }
    }

    private static func sysctlInt32(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func trackColumns(from defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: "trackTableVisibleColumns") ?? ["title", "artist", "album", "year", "duration"]
    }

    private static func uniqueInstallationId() -> String {
        let key = "diagnosticUniqueId"
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let new = UUID().uuidString
        defaults.set(new, forKey: key)
        return new
    }
}
