import Foundation

/// Encodes `nil` explicitly as JSON `null` (unlike plain `Optional`, which
/// keyed containers omit). Used where downstream report tooling expects keys
/// to remain present with `null` values when unset.
struct SnapshotNullable<Value: Encodable & Sendable>: Encodable, Sendable {
    let value: Value?

    init(_ value: Value?) {
        self.value = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

enum DiagnosticSnapshot {
    /// The library/playlist statistics that live on the `@MainActor`
    /// managers. Callers on a background queue (the termination/launch
    /// snapshot in `AppDelegate`) must capture this on the main actor
    /// *before* hopping off, since `payload` itself runs off-main so the
    /// sysctl/JSON work never blocks the UI thread.
    struct LibraryFields: Sendable {
        let folderCount: Int
        let trackCount: Int
        let artistCount: Int
        let albumCount: Int
        let playlistCount: Int
        let totalDurationSec: TimeInterval
        let totalSizeBytes: Int64
        let formats: [String: Int]
        let folderPaths: [String]
    }

    struct DeviceInfo: Encodable, Sendable {
        let os: String
        let model: SnapshotNullable<String>
        let arch: SnapshotNullable<String>
        let processor: SnapshotNullable<String>
        let physicalCores: SnapshotNullable<Int>
        let logicalCores: SnapshotNullable<Int>
        let memory: String
        let storageTotal: String?
        let storageAvailable: String?
    }

    struct Payload: Encodable, Sendable {
        struct AppSection: Encodable, Sendable {
            let name: String
            let version: String
            let bundleId: String
            let build: String
            let locale: String
        }

        struct LibrarySection: Encodable, Sendable {
            let available: Bool?
            let folderCount: Int?
            let trackCount: Int?
            let artistCount: Int?
            let albumCount: Int?
            let playlistCount: Int?
            let totalDurationSec: Int?
            let totalSize: String?
            let formats: [String: Int]?
            let folders: [String]?
            let lastScanDate: SnapshotNullable<String>
        }

        struct GeneralSettings: Encodable, Sendable {
            let startAtLogin: SnapshotNullable<Bool>
            let hideDuplicateTracks: SnapshotNullable<Bool>
        }

        struct AppearanceSettings: Encodable, Sendable {
            let miniPlayerAlwaysOnTop: SnapshotNullable<Bool>
            let colorMode: SnapshotNullable<String>
            let useArtworkColors: SnapshotNullable<Bool>
            let tintPlaybackControls: SnapshotNullable<Bool>
            let tintNowPlayingBackground: SnapshotNullable<Bool>
        }

        struct LibrarySettings: Encodable, Sendable {
            let discoverUpdateInterval: SnapshotNullable<String>
            let discoverTrackCount: SnapshotNullable<Int>
        }

        struct IntegrationsSettings: Encodable, Sendable {
            let onlineLyricsEnabled: SnapshotNullable<Bool>
            let artistInfoFetchEnabled: SnapshotNullable<Bool>
            let artistInfoPeriodicRefreshEnabled: SnapshotNullable<Bool>
            let internetRadioEnabled: SnapshotNullable<Bool>
        }

        struct SettingsSection: Encodable, Sendable {
            let general: GeneralSettings
            let appearance: AppearanceSettings
            let library: LibrarySettings
            let integrations: IntegrationsSettings
        }

        struct EqualizerSection: Encodable, Sendable {
            let eqEnabled: SnapshotNullable<Bool>
            let eqPreset: SnapshotNullable<String>
            let preampGain: SnapshotNullable<Double>
            let stereoWideningEnabled: SnapshotNullable<Bool>
            let customEQGains: [Double]?
        }

        struct OthersSection: Encodable, Sendable {
            let librarySelectedFilterType: SnapshotNullable<String>
            let albumSortBy: SnapshotNullable<String>
            let trackTableRowSize: SnapshotNullable<String>
            let entitySortAscending: SnapshotNullable<Bool>
            let playlistSortAscending: SnapshotNullable<Bool>
            let playlistSortFields: SnapshotNullable<String>
            let trackColumns: [String]
        }

        let phase: String
        let uniqueId: String
        let app: AppSection
        let device: DeviceInfo
        let library: LibrarySection
        let settings: SettingsSection
        let equalizer: EqualizerSection
        let others: OthersSection
    }

    /// Captures the `@MainActor`-isolated library/playlist counters. Must be
    /// called from the main actor; the result is a plain `Sendable` snapshot
    /// safe to hand to `payload`/`write` running off-main.
    @MainActor
    static func captureLibraryFields() -> LibraryFields? {
        guard let coordinator = AppCoordinator.shared else { return nil }
        let lm = coordinator.libraryManager
        let db = lm.databaseManager
        return LibraryFields(
            folderCount: lm.folders.count,
            trackCount: lm.totalTrackCount,
            artistCount: lm.artistCount,
            albumCount: lm.albumCount,
            playlistCount: coordinator.playlistManager.playlists.count,
            totalDurationSec: db.getTotalDuration(),
            totalSizeBytes: db.getTotalFileSize(),
            formats: db.getTrackCountsByFormat(),
            folderPaths: lm.folders.map { ($0.url.path as NSString).abbreviatingWithTildeInPath }
        )
    }

    /// Writes a single-entry snapshot of the current user settings, library
    /// statistics, app/OS info, and device hardware to the log file as
    /// pretty-printed JSON. Emitted at launch and termination so users can
    /// share the log for diagnosis. Always written regardless of the
    /// configured log level.
    ///
    /// `library` must be captured on the main actor first (see
    /// `captureLibraryFields()`) when calling this off-main.
    static func write(phase: String, library: LibraryFields?) {
        Logger.diagnostic(
            header: "DIAGNOSTIC SNAPSHOT (\(phase))",
            body: serialize(payload(phase: phase, library: library))
        )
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

    /// Builds the typed diagnostic snapshot payload (app/OS version, device
    /// hardware, library statistics, and grouped UserDefaults with token
    /// presence only, never values).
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

    /// Pretty-printed JSON string of the snapshot, for display in the
    /// "Report a Problem" disclosure and for attaching to a report. Runs on
    /// the main actor (called only from the "Report a Problem" view), so it
    /// captures the library fields itself rather than requiring the caller to.
    @MainActor
    static func prettyJSON(phase: String) -> String {
        serialize(payload(phase: phase, library: captureLibraryFields()))
    }

    /// Stable, anonymous installation id. Exposed so a report can carry it even
    /// when the user opts out of the full diagnostic snapshot (the Worker needs
    /// it as the rate-limit / daily-cap subject).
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

    /// The track table's visible columns, as `TrackTable` stores them.
    private static func trackColumns(from defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: "trackTableVisibleColumns") ?? ["title", "artist", "album", "year", "duration"]
    }

    /// Returns a stable, anonymous identifier for this installation.
    /// Generated as a random UUID on first call and persisted in UserDefaults.
    /// Survives app updates but resets on app data wipe or reinstall, the
    /// correct semantics for "this specific installation". Contains no hardware
    /// identifiers or user-derived data.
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

private extension UserDefaults {
    func nullableBool(_ key: String) -> SnapshotNullable<Bool> {
        SnapshotNullable(object(forKey: key) != nil ? bool(forKey: key) : nil)
    }

    func nullableString(_ key: String) -> SnapshotNullable<String> {
        SnapshotNullable(string(forKey: key))
    }

    func nullableInt(_ key: String) -> SnapshotNullable<Int> {
        SnapshotNullable(object(forKey: key) != nil ? integer(forKey: key) : nil)
    }

    func nullableDouble(_ key: String) -> SnapshotNullable<Double> {
        SnapshotNullable(object(forKey: key) != nil ? double(forKey: key) : nil)
    }
}
