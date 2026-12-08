//
// DatabaseMigration.swift
//
// This file contains the database migration infrastructure for Petrichor
// using GRDB's built-in migration system.
//

import Foundation
import GRDB

/// Manages database migrations using GRDB's built-in migration system
enum DatabaseMigrator {
    /// Creates and configures the database migrator with all migrations
    static func setupMigrator() -> GRDB.DatabaseMigrator {
        var migrator = GRDB.DatabaseMigrator()
        registerV1ToV5(on: &migrator)
        registerV6ToV10(on: &migrator)
        registerV11ToV15(on: &migrator)
        registerV16ToV20(on: &migrator)

        // MARK: - Future Migrations
        // Add new migrations here as: migrator.registerMigration("v21_description") { db in ... }
        // A column added to albums, artists or tracks lands after their artwork
        // BLOBs; reading it then walks every BLOB's overflow pages. Rebuild with
        // `moveColumnsToEnd` instead of a plain ADD COLUMN on those tables.

        return migrator
    }

    /// Apply all pending migrations to the database
    static func migrate(_ dbQueue: any DatabaseWriter) throws {
        let migrator = setupMigrator()
        try migrator.migrate(dbQueue)

        Logger.info("Database migrations completed")
    }
}
