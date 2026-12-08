import Foundation
import GRDB

// MARK: - Migration Helpers

extension Database {
    /// Helper to safely add a column if it doesn't exist
    func addColumnIfNotExists(
        table: String,
        column: String,
        type: Database.ColumnType,
        defaultValue: DatabaseValueConvertible? = nil,
        notNull: Bool = false
    ) throws {
        let columns = try self.columns(in: table)
        guard !columns.contains(where: { $0.name == column }) else { return }

        try self.alter(table: table) { t in
            var columnDef = t.add(column: column, type)
            if let defaultValue {
                columnDef = columnDef.defaults(to: defaultValue)
            }
            if notNull {
                columnDef = columnDef.notNull()
            }
        }
    }

    /// Rebuilds `table` with `columns` moved, in this order, to the end of each row.
    /// Call inside a transaction with foreign keys disabled.
    func moveColumnsToEnd(_ columns: [String], of table: String) throws {
        let current = try self.columns(in: table).map(\.name)
        guard Array(current.suffix(columns.count)) != columns else { return }

        let definitions = try reorderedColumnDefinitions(columns: columns, table: table)
        let dependents = try Row.fetchAll(
            self,
            sql: "SELECT type, name, sql FROM sqlite_master WHERE tbl_name = ? AND type IN ('index', 'trigger') AND sql IS NOT NULL",
            arguments: [table]
        )
        for row in dependents where row["type"] as String == "trigger" {
            try execute(sql: "DROP TRIGGER \"\(row["name"] as String)\"")
        }

        let sequence = (try tableExists("sqlite_sequence"))
            ? try Int64.fetchOne(self, sql: "SELECT seq FROM sqlite_sequence WHERE name = ?", arguments: [table])
            : nil

        let staging = "\(table)_reordered"
        try execute(sql: "CREATE TABLE \"\(staging)\" (\(definitions.joined(separator: ", ")))")
        let columnList = (current.filter { !columns.contains($0) } + columns).map { "\"\($0)\"" }.joined(separator: ", ")
        try copyAndDrainRows(from: table, to: staging, columnList: columnList)
        try finalizeReorderedTable(table: table, staging: staging, dependents: dependents, sequence: sequence)
    }

    private func reorderedColumnDefinitions(columns: [String], table: String) throws -> [String] {
        guard let createSQL = try String.fetchOne(
            self,
            sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
            arguments: [table]
        ),
              let open = createSQL.firstIndex(of: "("),
              let close = createSQL.lastIndex(of: ")") else {
            throw GRDB.DatabaseError(message: "No table definition for \(table)")
        }
        let definitions = Self.topLevelDefinitions(createSQL[createSQL.index(after: open)..<close])
        func isDefinition(_ definition: String, of column: String) -> Bool {
            definition.hasPrefix("\"\(column)\"")
        }
        let moved = columns.compactMap { column in definitions.first { isDefinition($0, of: column) } }
        guard moved.count == columns.count else {
            throw GRDB.DatabaseError(message: "Missing columns \(columns) in \(table)")
        }
        let kept = definitions.filter { definition in !columns.contains { isDefinition(definition, of: $0) } }
        return kept + moved
    }

    private func copyAndDrainRows(from table: String, to staging: String, columnList: String) throws {
        var lastRowID = Int64.min
        while let upper = try Int64.fetchOne(
            self,
            sql: "SELECT MAX(rowid) FROM (SELECT rowid FROM \"\(table)\" WHERE rowid > ? ORDER BY rowid LIMIT 100)",
            arguments: [lastRowID]
        ) {
            try execute(
                sql: "INSERT INTO \"\(staging)\" (\(columnList)) SELECT \(columnList) FROM \"\(table)\" WHERE rowid > ? AND rowid <= ?",
                arguments: [lastRowID, upper]
            )
            try execute(sql: "DELETE FROM \"\(table)\" WHERE rowid > ? AND rowid <= ?", arguments: [lastRowID, upper])
            lastRowID = upper
        }
    }

    private func finalizeReorderedTable(table: String, staging: String, dependents: [Row], sequence: Int64?) throws {
        try execute(sql: "DROP TABLE \"\(table)\"")
        try execute(sql: "ALTER TABLE \"\(staging)\" RENAME TO \"\(table)\"")
        for row in dependents {
            try execute(sql: row["sql"])
        }
        // Dropping the table forgot its AUTOINCREMENT high-water mark; keep deleted ids unused.
        guard let sequence else { return }
        try execute(
            sql: "UPDATE sqlite_sequence SET seq = MAX(seq, ?) WHERE name = ?",
            arguments: [sequence, table]
        )
        if changesCount == 0 {
            try execute(sql: "INSERT INTO sqlite_sequence (name, seq) VALUES (?, ?)", arguments: [table, sequence])
        }
    }

    /// Splits a CREATE TABLE body at commas outside parentheses and quotes.
    static func topLevelDefinitions(_ body: Substring) -> [String] {
        var definitions: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for character in body {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ",", depth == 0 {
                definitions.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
                continue
            } else {
                depth += parenDelta(for: character)
            }
            current.append(character)
        }
        definitions.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return definitions
    }

    private static func parenDelta(for character: Character) -> Int {
        if character == "(" { return 1 }
        if character == ")" { return -1 }
        return 0
    }

    /// Helper to create an index if it doesn't exist
    func createIndexIfNotExists(
        name: String,
        table: String,
        columns: [String],
        unique: Bool = false
    ) throws {
        let indexExists = try self.indexes(on: table).contains { $0.name == name }
        if !indexExists {
            try self.create(index: name, on: table, columns: columns, unique: unique, ifNotExists: true)
        }
    }

    /// Helper to create a table only if it doesn't exist
    func createTableIfNotExists(
        _ name: String,
        body: (TableDefinition) throws -> Void
    ) throws {
        try self.create(table: name, ifNotExists: true, body: body)
    }
}
