import Foundation
import GRDB

extension DatabaseManager {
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
}
