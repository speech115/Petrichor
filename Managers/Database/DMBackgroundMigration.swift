//
// DatabaseManager class extension
//
// Coordinates background data transformations that run asynchronously after
// app launch without blocking the UI. Individual migration implementations live
// in DMBackgroundArtworkMigrations.swift and DMBackgroundArtistMigrations.swift.
//

import Foundation
import GRDB

extension DatabaseManager {
    static let artworkMigrationIdentifier = "v8_background_convert_artwork_to_heic"
    static let knownArtistsMigrationIdentifier = "v9_background_rebuild_artist_associations"
    static let albumArtistBackfillIdentifier = "v12_background_backfill_album_artists"
    static let thumbnailBackfillIdentifier = "v13_background_fill_artwork_thumbnail"
    static let jpegThumbnailIdentifier = "v16_background_jpeg_thumbnails"
    static let artworkColumnsLastIdentifier = "v16_background_move_artwork_columns_last"

    /// Returns true if at least one migration actually performed data work, so the
    /// caller can refresh category/sidebar caches that the migration may have changed.
    @discardableResult
    func runPendingBackgroundMigrations() async -> Bool {
        let pending = await fetchPendingBackgroundMigrations()
        guard !pending.isEmpty else { return false }

        // Skip migrations on a fresh/empty database — nothing to migrate.
        let trackCount = (try? await dbQueue.read { db in try Track.fetchCount(db) }) ?? 0
        if trackCount == 0 {
            await skipPendingMigrationsOnEmptyDB(pending)
            return false
        }

        for (identifier, progress) in pending {
            await runBackgroundMigration(identifier: identifier, progress: progress)
        }
        return true
    }

    private func fetchPendingBackgroundMigrations() async -> [(identifier: String, progress: String?)] {
        do {
            return try await dbQueue.read { db -> [(String, String?)] in
                guard try db.tableExists("background_migrations") else { return [] }
                // Run in version order: by text, v12 and v16 sort before v8 and v9.
                let sql = """
                    SELECT identifier, progress FROM background_migrations \
                    WHERE completed_at IS NULL \
                    ORDER BY CAST(SUBSTR(identifier, 2, INSTR(identifier, '_') - 2) AS INTEGER), identifier
                    """
                return try Row.fetchAll(db, sql: sql)
                    .map { ($0["identifier"], $0["progress"]) }
            }
        } catch {
            Logger.error("Failed to read pending background migrations: \(error)")
            return []
        }
    }

    private func skipPendingMigrationsOnEmptyDB(_ pending: [(identifier: String, progress: String?)]) async {
        // Column order is schema, not data: a fresh database still gets it,
        // and the rebuild of empty tables is instant.
        if pending.contains(where: { $0.identifier == Self.artworkColumnsLastIdentifier }) {
            await moveArtworkColumnsLast()
        }
        for (identifier, _) in pending {
            completeBackgroundMigration(identifier)
        }
        Logger.info("Skipped \(pending.count) background migrations on empty database")
    }

    private func runBackgroundMigration(identifier: String, progress: String?) async {
        let handlers: [String: (String?) async -> Void] = [
            Self.artworkMigrationIdentifier: { await self.convertArtworkToHEIC(progress: $0) },
            Self.knownArtistsMigrationIdentifier: { await self.loadKnownArtistsAndRebuild(progress: $0) },
            Self.albumArtistBackfillIdentifier: { await self.backfillAlbumArtists(progress: $0) },
            Self.thumbnailBackfillIdentifier: { await self.fillArtworkThumbnails(progress: $0) },
            Self.jpegThumbnailIdentifier: { await self.convertThumbnailsToJPEG(progress: $0) },
            Self.artworkColumnsLastIdentifier: { _ in await self.moveArtworkColumnsLast() }
        ]
        guard let handler = handlers[identifier] else {
            Logger.warning("Unknown background migration: \(identifier)")
            return
        }
        await handler(progress)
    }

    // MARK: - Migration State

    func isActiveBackgroundMigrationResumable() -> Bool {
        do {
            return try dbQueue.read { db -> Bool in
                guard try db.tableExists("background_migrations") else { return true }
                return try Bool.fetchOne(
                    db,
                    sql: "SELECT resumable FROM background_migrations WHERE completed_at IS NULL LIMIT 1"
                ) ?? true
            }
        } catch {
            return true
        }
    }

    // MARK: - v16: Artwork Columns Last

    /// Rebuilds the three artwork-carrying tables with their BLOBs last (see
    /// `Database.moveColumnsToEnd`). One transaction per table, with foreign
    /// keys off so the batched deletes do not cascade into junction rows.
    private func moveArtworkColumnsLast() async {
        let moves: [(table: String, columns: [String])] = [
            ("albums", ["artwork_thumbnail", "artwork_data"]),
            ("artists", ["artwork_thumbnail", "artwork_data"]),
            ("tracks", ["track_artwork_data"])
        ]
        do {
            for move in moves {
                try await dbQueue.writeWithoutTransaction { db in
                    try db.execute(sql: "PRAGMA foreign_keys = OFF")
                    defer { try? db.execute(sql: "PRAGMA foreign_keys = ON") }
                    try db.inTransaction {
                        try db.moveColumnsToEnd(move.columns, of: move.table)
                        return .commit
                    }
                }
            }
            // The rebuild passed every artwork page through the WAL.
            checkpoint()
            completeBackgroundMigration(Self.artworkColumnsLastIdentifier)
            Logger.info("Moved artwork columns to the end of their rows")
        } catch {
            Logger.error("Artwork column move failed (will retry next launch): \(error)")
        }
    }

    // MARK: - Helpers

    // Migrations already run off-main; keep non-Sendable GRDB rows in that
    // synchronous context instead of selecting the async read overload.
    func readMigrationRows(_ fetch: (Database) throws -> [Row]) throws -> [Row] {
        try dbQueue.read(fetch)
    }

    func decodeMigrationProgress<State: Decodable>(_ progress: String?, as type: State.Type = State.self) -> State? {
        guard let data = progress?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func saveMigrationProgress<State: Encodable>(_ state: State, identifier: String) {
        guard let data = try? JSONEncoder().encode(state),
              let json = String(data: data, encoding: .utf8) else { return }
        updateMigrationProgress(identifier, progress: json)
    }

    func updateMigrationProgress(_ identifier: String, progress: String) {
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE background_migrations SET progress = ? WHERE identifier = ?",
                    arguments: [progress, identifier]
                )
            }
        } catch {
            Logger.error("Failed to update migration progress for \(identifier): \(error)")
        }
    }

    func completeBackgroundMigration(_ identifier: String) {
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE background_migrations SET completed_at = ?, progress = NULL WHERE identifier = ?",
                    arguments: [Date(), identifier]
                )
            }
        } catch {
            Logger.error("Failed to mark migration \(identifier) as completed: \(error)")
        }
    }
}
