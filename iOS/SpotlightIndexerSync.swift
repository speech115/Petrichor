//
// SpotlightIndexerSync (iOS)
//
// Sync passes for SpotlightIndexer, separated from snapshot/observer
// management so both files stay concise.
//

import CoreSpotlight
import Foundation

extension SpotlightIndexer {
    struct Changes {
        var indexed = 0
        var deleted = 0
    }

    private struct EntitySyncSpec<Key: Hashable & Sendable> {
        let domain: String
        let snapshotKey: String
        let entityName: String
        let keyString: (Key) -> String
        let makeItems: ([Key]) async throws -> [CSSearchableItem]
        let current: [Key: String]
    }

    func performSync(databaseManager: DatabaseManager) async throws {
        let startedAt = Date()

        let trackChanges = try await syncTracks(databaseManager: databaseManager)
        let albumChanges = try await syncAlbums(databaseManager: databaseManager)
        let artistChanges = try await syncArtists(databaseManager: databaseManager)

        let totalIndexed = trackChanges.indexed + albumChanges.indexed + artistChanges.indexed
        let totalDeleted = trackChanges.deleted + albumChanges.deleted + artistChanges.deleted
        let elapsed = Date().timeIntervalSince(startedAt)
        if totalIndexed == 0 && totalDeleted == 0 {
            Logger.info(String(format: "Spotlight: library unchanged, checked in %.2f s", elapsed))
            return
        }

        Logger.info(
            String(
                format: "Spotlight: indexed %d items (%d tracks, %d albums, %d artists), deleted %d, in %.1f s",
                totalIndexed,
                trackChanges.indexed,
                albumChanges.indexed,
                artistChanges.indexed,
                totalDeleted,
                elapsed
            )
        )
    }

    /// One sync pass over a single entity kind: diff the current fingerprints
    /// against the snapshot, delete stale entries, then chunk-index the rest
    /// and advance the snapshot per chunk.
    private func syncEntityKind<Key: Hashable & Sendable>(
        _ spec: EntitySyncSpec<Key>
    ) async throws -> Changes {
        let generation = resetGeneration
        var snapshot = loadSnapshot(spec.snapshotKey)
        let plan = SpotlightSyncPlan(current: spec.current, snapshot: snapshot, keyString: spec.keyString)

        // A reset that landed while this pass was mid-flight bumped the
        // generation; the wipe already cleared the index+snapshot, so this pass
        // must not write its pre-reset state back over it.
        guard generation == resetGeneration else { return Changes() }

        let deletedCount = try await deleteStaleEntries(
            plan.stale,
            spec: spec,
            snapshot: &snapshot
        )
        try await indexItemChunks(
            plan.toIndex,
            generation: generation,
            spec: spec,
            snapshot: &snapshot
        )
        return Changes(indexed: plan.toIndex.count, deleted: deletedCount)
    }

    private func deleteStaleEntries<Key: Hashable & Sendable>(
        _ stale: [String],
        spec: EntitySyncSpec<Key>,
        snapshot: inout [String: String]
    ) async throws -> Int {
        guard !stale.isEmpty else { return 0 }
        let identifiers = stale.map { SpotlightDomain.identifier(domain: spec.domain, value: $0) }
        try await index.deleteSearchableItems(withIdentifiers: identifiers)
        for key in stale {
            snapshot.removeValue(forKey: key)
        }
        saveSnapshot(snapshot, spec.snapshotKey)
        Logger.info("Spotlight: deleted \(stale.count) stale \(spec.entityName) entries from the index")
        return stale.count
    }

    private func indexItemChunks<Key: Hashable & Sendable>(
        _ toIndex: [Key],
        generation: Int,
        spec: EntitySyncSpec<Key>,
        snapshot: inout [String: String]
    ) async throws {
        for chunk in stride(from: 0, to: toIndex.count, by: chunkSize) {
            guard generation == resetGeneration else { return }
            let keys = Array(toIndex[chunk..<min(chunk + chunkSize, toIndex.count)])
            let items = try await spec.makeItems(keys)
            guard !items.isEmpty else { continue }
            try await index.indexSearchableItems(items)
            for key in keys {
                snapshot[spec.keyString(key)] = spec.current[key] ?? ""
            }
            saveSnapshot(snapshot, spec.snapshotKey)
        }
    }

    // MARK: - Tracks

    private func syncTracks(databaseManager: DatabaseManager) async throws -> Changes {
        let current = try await SpotlightCatalog.trackFingerprints(in: databaseManager)
        let spec = EntitySyncSpec<Int64>(
            domain: SpotlightDomain.track,
            snapshotKey: Keys.trackSnapshot,
            entityName: "track",
            keyString: { String($0) },
            makeItems: { ids in
                try await SpotlightCatalog.trackItems(ids: ids, in: databaseManager)
            },
            current: current
        )
        return try await syncEntityKind(spec)
    }

    // MARK: - Albums

    private func syncAlbums(databaseManager: DatabaseManager) async throws -> Changes {
        let current = try await SpotlightCatalog.albumDigests(in: databaseManager)
        let spec = EntitySyncSpec<Int64>(
            domain: SpotlightDomain.album,
            snapshotKey: Keys.albumSnapshot,
            entityName: "album",
            keyString: { String($0) },
            makeItems: { ids in
                try await SpotlightCatalog.albumItems(ids: ids, digests: current, in: databaseManager)
            },
            current: current.mapValues { $0.fingerprint }
        )
        return try await syncEntityKind(spec)
    }

    // MARK: - Artists

    private func syncArtists(databaseManager: DatabaseManager) async throws -> Changes {
        let current = try await SpotlightCatalog.artistDigests(in: databaseManager)
        let spec = EntitySyncSpec<String>(
            domain: SpotlightDomain.artist,
            snapshotKey: Keys.artistSnapshot,
            entityName: "artist",
            keyString: { $0 },
            makeItems: { names in
                try await SpotlightCatalog.artistItems(names: names, digests: current, in: databaseManager)
            },
            current: current.mapValues { $0.fingerprint }
        )
        return try await syncEntityKind(spec)
    }
}
