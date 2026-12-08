//
//  DiagnosticSnapshotModels.swift
//  Petrichor
//
//  Typed Encodable/Sendable schema types for DiagnosticSnapshot.
//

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

extension DiagnosticSnapshot {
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
}

extension UserDefaults {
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
