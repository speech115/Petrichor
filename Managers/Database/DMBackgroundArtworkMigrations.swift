//
// Artwork-related background migrations (v8 HEIC compression, v13 thumbnail
// backfill, v16 JPEG thumbnail conversion).
//

import Foundation
import GRDB

extension DatabaseManager {
    private struct TableOffsetProgress: Codable {
        let table: String
        let offset: Int
    }

    private struct ArtworkTableConfig: Sendable {
        let name: String
        let idColumn: String
        let labelColumn: String
        let dataColumn: String
        let thumbnailColumn: String?

        init(_ name: String, label: String, data: String, idColumn: String = "id", thumbnail: String? = nil) {
            self.name = name
            self.idColumn = idColumn
            self.labelColumn = label
            self.dataColumn = data
            self.thumbnailColumn = thumbnail
        }
    }

    // MARK: - v8: Convert Artwork to HEIC

    private static let artworkTables: [ArtworkTableConfig] = [
        ArtworkTableConfig("albums", label: "title", data: "artwork_data"),
        ArtworkTableConfig("artists", label: "name", data: "artwork_data"),
        ArtworkTableConfig("tracks", label: "filename", data: "track_artwork_data"),
        ArtworkTableConfig("playlists", label: "name", data: "cover_artwork_data")
    ]

    func convertArtworkToHEIC(progress: String?) async {
        await NotificationManager.shared.startActivity(String(localized: "Optimizing Library..."))
        let sizeBefore = DatabaseFactory.databaseFileSize() ?? 0
        let resume = resolvedTableOffset(from: progress, tables: Self.artworkTables, label: "artwork optimization")

        do {
            let totalRows = try await countNonNilArtworkRows(in: Self.artworkTables)
            Logger.info("Starting artwork optimization: \(totalRows) total rows")
            try await runPagedArtworkMigration(
                tables: Self.artworkTables,
                resume: resume,
                totalRows: totalRows,
                identifier: Self.artworkMigrationIdentifier,
                verb: ("Optimized", "artworks", "skipped")
            ) { rows, config in try self.compressArtworkBatch(rows, config: config) }
            try await vacuumDatabase()
            completeBackgroundMigration(Self.artworkMigrationIdentifier)
            await reportArtworkOptimizationCompletion(sizeBefore: sizeBefore)
        } catch {
            await NotificationManager.shared.stopActivity()
            await NotificationManager.shared.addMessage(.error, String(localized: "Failed to optimize library"))
            Logger.error("Artwork optimization failed: \(error)")
        }
    }

    private func compressArtworkBatch(_ rows: [Row], config: ArtworkTableConfig) throws -> Int {
        let sourcePrefix = config.name.hasSuffix("s") ? String(config.name.dropLast()) : config.name
        var updates: [(DatabaseValue, Data)] = []
        for row in rows {
            guard let original: Data = row[config.dataColumn] else { continue }
            let idValue: DatabaseValue = row[config.idColumn]
            guard !idValue.isNull else { continue }
            let name: String? = row[config.labelColumn]
            guard let compressed = ImageUtils.compressImage(
                from: original,
                source: "\(sourcePrefix): \(name ?? "id=\(idValue)")"
            ), compressed.count < original.count else { continue }
            updates.append((idValue, compressed))
        }
        try writeArtworkColumnUpdates(updates, config: config, column: config.dataColumn)
        return updates.count
    }

    private func reportArtworkOptimizationCompletion(sizeBefore: Int64) async {
        let sizeAfter = DatabaseFactory.databaseFileSize() ?? 0
        let spaceSaved = max(0, sizeBefore - sizeAfter)
        await NotificationManager.shared.stopActivity()
        if spaceSaved > 0 {
            let savedMB = String(format: "%.1f", Double(spaceSaved) / (1024.0 * 1024.0))
            await NotificationManager.shared.addMessage(.info, String(localized: "Library optimized - reclaimed \(savedMB) MB"))
        } else {
            await NotificationManager.shared.addMessage(.info, String(localized: "Library optimized"))
        }
        Logger.info("Artwork optimization completed")
    }

    // MARK: - v13: Backfill artwork thumbnails

    // Paging over `artwork_data != nil` keeps offsets stable while writing `artwork_thumbnail`.
    private static let thumbnailTables: [ArtworkTableConfig] = [
        ArtworkTableConfig("albums", label: "title", data: "artwork_data", thumbnail: "artwork_thumbnail"),
        ArtworkTableConfig("artists", label: "name", data: "artwork_data", thumbnail: "artwork_thumbnail")
    ]

    func fillArtworkThumbnails(progress: String?) async {
        await NotificationManager.shared.startActivity(String(localized: "Generating Thumbnails..."))
        let resume = resolvedTableOffset(from: progress, tables: Self.thumbnailTables, label: "thumbnail backfill")

        do {
            let totalRows = try await countNonNilArtworkRows(in: Self.thumbnailTables)
            guard totalRows > 0 else {
                completeBackgroundMigration(Self.thumbnailBackfillIdentifier)
                await NotificationManager.shared.stopActivity()
                Logger.info("No artwork rows to thumbnail, marking backfill complete")
                return
            }

            Logger.info("Starting thumbnail backfill: \(totalRows) rows")
            try await runPagedArtworkMigration(
                tables: Self.thumbnailTables,
                resume: resume,
                totalRows: totalRows,
                identifier: Self.thumbnailBackfillIdentifier,
                verb: ("Generated", "thumbnails", "already present")
            ) { rows, config in try self.generateThumbnailBatch(rows, config: config) }
            completeBackgroundMigration(Self.thumbnailBackfillIdentifier)
            await NotificationManager.shared.stopActivity()
            Logger.info("Thumbnail backfill completed")
        } catch {
            // Leave completed_at NULL so it resumes from the saved offset next launch.
            await NotificationManager.shared.stopActivity()
            Logger.error("Thumbnail backfill failed (will resume next launch): \(error)")
        }
    }

    private func generateThumbnailBatch(_ rows: [Row], config: ArtworkTableConfig) throws -> Int {
        guard let thumbnailColumn = config.thumbnailColumn else { return 0 }
        let sourcePrefix = config.name.hasSuffix("s") ? String(config.name.dropLast()) : config.name
        var updates: [(DatabaseValue, Data)] = []
        for row in rows {
            guard let original: Data = row[config.dataColumn], row[thumbnailColumn] == nil else { continue }
            let idValue: DatabaseValue = row[config.idColumn]
            guard !idValue.isNull else { continue }
            let name: String? = row[config.labelColumn]
            guard let thumbnail = ImageUtils.makeThumbnail(
                from: original,
                source: "\(sourcePrefix): \(name ?? "id=\(idValue)")"
            ) else { continue }
            updates.append((idValue, thumbnail))
        }
        try writeArtworkColumnUpdates(updates, config: config, column: thumbnailColumn)
        return updates.count
    }

    // MARK: - v16: JPEG Thumbnails

    private struct JPEGThumbnailProgress: Codable {
        let table: String
        let lastID: Int64
    }

    /// Re-encodes HEIC thumbnails as JPEG from full artwork when available.
    func convertThumbnailsToJPEG(progress: String?) async {
        let tables: [(name: String, label: String)] = [("albums", "title"), ("artists", "name")]
        let decoded = decodeMigrationProgress(progress, as: JPEGThumbnailProgress.self)
        let resume = decoded ?? JPEGThumbnailProgress(table: tables[0].name, lastID: 0)
        let startIndex = tables.firstIndex { $0.name == resume.table } ?? 0

        await NotificationManager.shared.startActivity(String(localized: "Generating Thumbnails..."))
        do {
            try await Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                for table in tables[startIndex...] {
                    let initialLastID = table.name == resume.table ? resume.lastID : 0
                    try self.convertTableThumbnailsToJPEG(table: table.name, label: table.label, initialLastID: initialLastID)
                }
            }.value
            completeBackgroundMigration(Self.jpegThumbnailIdentifier)
        } catch {
            Logger.error("JPEG thumbnail conversion failed (will resume next launch): \(error)")
        }
        await NotificationManager.shared.stopActivity()
    }

    private func convertTableThumbnailsToJPEG(table: String, label: String, initialLastID: Int64) throws {
        var lastID = initialLastID
        var converted = 0
        while true {
            let rows = try readMigrationRows { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, \(label) AS label, artwork_thumbnail, artwork_data
                        FROM \(table) WHERE id > ? AND artwork_thumbnail IS NOT NULL ORDER BY id LIMIT 50
                        """,
                    arguments: [lastID]
                )
            }
            guard let last = rows.last else { break }
            let updates = rows.compactMap { jpegThumbnailUpdate(for: $0, table: table) }
            try dbQueue.write { db in
                for (id, data) in updates {
                    try db.execute(sql: "UPDATE \(table) SET artwork_thumbnail = ? WHERE id = ?", arguments: [data, id])
                }
            }
            converted += updates.count
            lastID = last["id"]
            saveMigrationProgress(JPEGThumbnailProgress(table: table, lastID: lastID), identifier: Self.jpegThumbnailIdentifier)
        }
        Logger.info("Re-encoded \(converted) \(table) thumbnails as JPEG")
    }

    private func jpegThumbnailUpdate(for row: Row, table: String) -> (Int64, Data)? {
        let thumbnail: Data = row["artwork_thumbnail"]
        guard !ImageUtils.isJPEG(thumbnail) else { return nil }
        let original: Data = row["artwork_data"] ?? thumbnail
        let label: String? = row["label"]
        guard let jpeg = ImageUtils.makeThumbnail(from: original, source: "\(table): \(label ?? "?")") else { return nil }
        return (row["id"], jpeg)
    }

    // MARK: - Shared Artwork Table Helpers

    private func runPagedArtworkMigration(
        tables: [ArtworkTableConfig],
        resume: (startIndex: Int, offset: Int),
        totalRows: Int,
        identifier: String,
        verb: (action: String, noun: String, skipNote: String),
        processBatch: @escaping @Sendable ([Row], ArtworkTableConfig) throws -> Int
    ) async throws {
        try await Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            var totalProcessed = try await self.initialProcessedCount(tables: tables, resume: resume, totalRows: totalRows)

            for tableIndex in resume.startIndex..<tables.count {
                let config = tables[tableIndex]
                var offset = tableIndex == resume.startIndex ? resume.offset : 0
                var counts = (updated: 0, skipped: 0)

                while true {
                    let rows = try self.fetchArtworkBatch(config: config, limit: 50, offset: offset)
                    if rows.isEmpty { break }

                    let updated = try processBatch(rows, config)
                    counts.updated += updated
                    counts.skipped += rows.count - updated
                    totalProcessed += rows.count
                    offset += 50

                    await NotificationManager.shared.updateActivityProgress(current: totalProcessed, total: totalRows)
                    self.saveMigrationProgress(TableOffsetProgress(table: config.name, offset: offset), identifier: identifier)
                }

                let skipInfo = counts.skipped > 0 ? " (\(counts.skipped) \(verb.skipNote))" : ""
                Logger.info("\(verb.action) \(counts.updated) \(config.name) \(verb.noun)\(skipInfo)")
            }
        }.value
    }

    private func resolvedTableOffset(
        from progress: String?,
        tables: [ArtworkTableConfig],
        label: String
    ) -> (startIndex: Int, offset: Int) {
        if let state = decodeMigrationProgress(progress, as: TableOffsetProgress.self) {
            Logger.info("Resuming \(label) from \(state.table) at offset \(state.offset)")
            return (tables.firstIndex { $0.name == state.table } ?? 0, state.offset)
        }
        return (0, 0)
    }

    private func countNonNilArtworkRows(in tables: [ArtworkTableConfig]) async throws -> Int {
        try await dbQueue.read { db in
            try tables.reduce(0) { total, config in
                let count = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM \(config.name) WHERE \(config.dataColumn) IS NOT NULL"
                ) ?? 0
                return total + count
            }
        }
    }

    private func initialProcessedCount(
        tables: [ArtworkTableConfig],
        resume: (startIndex: Int, offset: Int),
        totalRows: Int
    ) async throws -> Int {
        guard resume.startIndex > 0 || resume.offset > 0 else { return 0 }
        let totalProcessed = try await dbQueue.read { db -> Int in
            var processed = 0
            for idx in 0..<resume.startIndex {
                let config = tables[idx]
                processed += try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM \(config.name) WHERE \(config.dataColumn) IS NOT NULL"
                ) ?? 0
            }
            return processed + resume.offset
        }
        await NotificationManager.shared.updateActivityProgress(current: totalProcessed, total: totalRows)
        return totalProcessed
    }

    private func fetchArtworkBatch(config: ArtworkTableConfig, limit: Int, offset: Int) throws -> [Row] {
        let extra = config.thumbnailColumn.map { ", \($0)" } ?? ""
        let sql = """
            SELECT \(config.idColumn), \(config.labelColumn), \(config.dataColumn)\(extra)
            FROM \(config.name) WHERE \(config.dataColumn) IS NOT NULL LIMIT ? OFFSET ?
            """
        return try readMigrationRows { db in
            try Row.fetchAll(db, sql: sql, arguments: [limit, offset])
        }
    }

    private func writeArtworkColumnUpdates(_ updates: [(DatabaseValue, Data)], config: ArtworkTableConfig, column: String) throws {
        guard !updates.isEmpty else { return }
        try dbQueue.write { db in
            for (rowID, data) in updates {
                try db.execute(
                    sql: "UPDATE \(config.name) SET \(column) = ? WHERE \(config.idColumn) = ?",
                    arguments: [data, rowID]
                )
            }
        }
    }
}
