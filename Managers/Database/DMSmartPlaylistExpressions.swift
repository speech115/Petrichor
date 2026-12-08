import Foundation
import GRDB

extension DatabaseManager {
    private static let stringSmartFields: [String: Column] = [
        "title": Track.Columns.title,
        "artist": Track.Columns.artist,
        "album": Track.Columns.album,
        "albumArtist": Track.Columns.albumArtist,
        "genre": Track.Columns.genre,
        "composer": Track.Columns.composer,
        "filename": Track.Columns.path,
    ]

    private static let numericSmartFields: [String: Column] = [
        "playCount": Track.Columns.playCount,
        "duration": Track.Columns.duration,
        "trackNumber": Track.Columns.trackNumber,
        "discNumber": Track.Columns.discNumber,
    ]

    private static let dateSmartFields: [String: Column] = [
        "lastPlayedDate": Track.Columns.lastPlayedDate,
        "dateAdded": Track.Columns.dateAdded,
    ]

    private static let sortColumns: [String: Column] = [
        "title": Track.Columns.title,
        "artist": Track.Columns.artist,
        "album": Track.Columns.album,
        "playCount": Track.Columns.playCount,
        "dateAdded": Track.Columns.dateAdded,
        "duration": Track.Columns.duration,
        "year": Track.Columns.year,
        "genre": Track.Columns.genre,
        "trackNumber": Track.Columns.trackNumber,
        "discNumber": Track.Columns.discNumber,
        "filename": Track.Columns.path,
    ]

    /// Build WHERE clause from smart playlist criteria
    internal func buildWhereClause(for criteria: SmartPlaylistCriteria) -> SQLExpression? {
        let expressions = criteria.rules.compactMap { rule in
            buildExpression(for: rule)
        }

        guard let first = expressions.first else { return nil }

        switch criteria.matchType {
        case .all:
            return expressions.dropFirst().reduce(first) { $0 && $1 }
        case .any:
            return expressions.dropFirst().reduce(first) { $0 || $1 }
        }
    }

    /// Build SQL expression for a single rule
    private func buildExpression(for rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        if let affirmativeCondition = rule.condition.affirmativeTwin {
            return buildNegatedExpression(for: rule, affirmativeCondition: affirmativeCondition)
        }
        if let column = Self.stringSmartFields[rule.field] {
            return buildStringExpression(column: column, rule: rule)
        }
        if let column = Self.numericSmartFields[rule.field] {
            return buildNumericExpression(column: column, rule: rule)
        }
        if let column = Self.dateSmartFields[rule.field] {
            return buildDateExpression(column: column, rule: rule)
        }
        return buildSpecialFieldExpression(for: rule)
    }

    private func buildNegatedExpression(
        for rule: SmartPlaylistCriteria.Rule,
        affirmativeCondition: SmartPlaylistCriteria.Condition
    ) -> SQLExpression? {
        let affirmativeRule = SmartPlaylistCriteria.Rule(
            field: rule.field,
            condition: affirmativeCondition,
            value: rule.value
        )
        guard let expression = buildExpression(for: affirmativeRule) else {
            return nil
        }
        // Unlike NOT, IS NOT 1 treats a NULL affirmative result as false and includes it.
        return SQL("(\(expression)) IS NOT 1").sqlExpression
    }

    private func buildSpecialFieldExpression(for rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        switch rule.field {
        case "isFavorite":
            return buildBooleanExpression(column: Track.Columns.isFavorite, rule: rule)
        case "year":
            return buildYearExpression(column: Track.Columns.year, rule: rule)
        default:
            Logger.warning("Unsupported smart playlist field: \(rule.field)")
            return nil
        }
    }

    // MARK: - Expression Builders

    private func buildLikePattern(for value: String, condition: SmartPlaylistCriteria.Condition) -> String {
        switch condition {
        case .contains:
            return "%\(value)%"
        case .startsWith:
            return "\(value)%"
        case .endsWith:
            return "%\(value)"
        default:
            return "%\(value)%"
        }
    }

    private func buildBooleanExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        let value = rule.value.lowercased() == "true"
        guard rule.condition == .equals else { return nil }
        return column == value
    }

    private func buildStringExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        switch rule.condition {
        case .equals:
            return column.collating(.nocase) == rule.value
        case .contains, .startsWith, .endsWith:
            let pattern = buildLikePattern(for: rule.value, condition: rule.condition)
            return column.collating(.nocase).like(pattern)
        case .regex:
            // SQLite calls regexp(pattern, value) for the `value REGEXP pattern` syntax.
            return SQL("\(column) REGEXP \(rule.value)").sqlExpression
        default:
            return nil
        }
    }

    private static let numericComparators: [SmartPlaylistCriteria.Condition: @Sendable (Column, Double) -> SQLExpression] = [
        // Match the whole integer unit so a fractional-second duration still matches a "M:SS" rule.
        .equals: { $0 >= $1 && $0 < $1 + 1 },
        .greaterThan: { $0 > $1 },
        .greaterThanOrEqual: { $0 >= $1 },
        .lessThan: { $0 < $1 },
        .lessThanOrEqual: { $0 <= $1 },
    ]

    private func buildNumericExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        guard let numericValue = Double(rule.value),
              let makeExpression = Self.numericComparators[rule.condition] else {
            return nil
        }
        return makeExpression(column, numericValue)
    }

    private func buildDateExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        if rule.value.hasSuffix("days") {
            return buildRelativeDateExpression(column: column, rule: rule)
        }
        if let day = SmartPlaylistDate.date(from: rule.value) {
            return buildAbsoluteDateExpression(column: column, day: day, condition: rule.condition)
        }
        return nil
    }

    private func buildRelativeDateExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        let daysString = rule.value.replacingOccurrences(of: "days", with: "")
        guard let days = Int(daysString) else { return nil }
        let cutoffDate = Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)

        switch rule.condition {
        case .greaterThan:
            return column != nil && column > cutoffDate
        case .lessThan:
            return column != nil && column < cutoffDate
        default:
            return nil
        }
    }

    private func buildAbsoluteDateExpression(
        column: Column,
        day: Date,
        condition: SmartPlaylistCriteria.Condition
    ) -> SQLExpression? {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: day)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else { return nil }

        switch condition {
        case .equals:
            return column != nil && column >= startOfDay && column < nextDay
        case .greaterThan:
            return column != nil && column >= nextDay
        case .lessThan:
            return column != nil && column < startOfDay
        default:
            return nil
        }
    }

    private func buildYearExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        // CAST makes greater/less compare numeric and turns non-numeric years into 0, which we exclude.
        switch rule.condition {
        case .equals:
            return column == rule.value
        case .greaterThan, .lessThan:
            guard let yearValue = Int(rule.value) else { return nil }
            let numericYear = cast(column, as: .integer)
            return rule.condition == .greaterThan
                ? numericYear > yearValue
                : numericYear > 0 && numericYear < yearValue
        default:
            return buildStringExpression(column: column, rule: rule)
        }
    }

    // MARK: - Sorting

    func applySorting(to query: QueryInterfaceRequest<Track>, criteria: SmartPlaylistCriteria) -> QueryInterfaceRequest<Track> {
        guard let sortBy = criteria.sortBy else { return query }
        let expression: SQLExpression
        switch sortBy {
        case "lastPlayedDate":
            let nilDate = criteria.sortAscending ? Date.distantPast : Date.distantFuture
            expression = Track.Columns.lastPlayedDate ?? nilDate
        case "dateFavorited":
            expression = Track.Columns.dateFavorited ?? Date.distantPast
        default:
            guard let column = Self.sortColumns[sortBy] else { return query }
            expression = column.sqlExpression
        }
        return query.order(criteria.sortAscending ? expression.asc : expression.desc)
    }
}
