import Foundation
import GRDB

private extension SmartField {
    var column: Column {
        switch self {
        case .title: Track.Columns.title
        case .artist: Track.Columns.artist
        case .album: Track.Columns.album
        case .albumArtist: Track.Columns.albumArtist
        case .genre: Track.Columns.genre
        case .composer: Track.Columns.composer
        case .filename: Track.Columns.path
        case .year: Track.Columns.year
        case .playCount: Track.Columns.playCount
        case .trackNumber: Track.Columns.trackNumber
        case .discNumber: Track.Columns.discNumber
        case .duration: Track.Columns.duration
        case .lastPlayedDate: Track.Columns.lastPlayedDate
        case .dateAdded: Track.Columns.dateAdded
        case .isFavorite: Track.Columns.isFavorite
        }
    }
}

extension DatabaseManager {
    /// Build WHERE clause from smart playlist criteria
    internal func buildWhereClause(for criteria: SmartPlaylistCriteria) -> SQLExpression? {
        let expressions = criteria.rules.compactMap(buildExpression)
        guard !expressions.isEmpty else { return nil }
        return expressions.joined(operator: criteria.matchType == .all ? .and : .or)
    }

    /// Build SQL expression for a single rule
    private func buildExpression(for rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        if let affirmativeCondition = rule.condition.affirmativeTwin {
            return buildNegatedExpression(for: rule, affirmativeCondition: affirmativeCondition)
        }
        guard let field = SmartField(rawValue: rule.field) else {
            Logger.warning("Unsupported smart playlist field: \(rule.field)")
            return nil
        }
        switch field.valueKind {
        case .text: return buildStringExpression(column: field.column, rule: rule)
        case .number, .duration:
            return field == .year
                ? buildYearExpression(column: field.column, rule: rule)
                : buildNumericExpression(column: field.column, rule: rule)
        case .date: return buildDateExpression(column: field.column, rule: rule)
        case .boolean: return rule.condition == .equals ? field.column == (rule.value.lowercased() == "true") : nil
        }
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

    // MARK: - Expression Builders

    private func buildStringExpression(column: Column, rule: SmartPlaylistCriteria.Rule) -> SQLExpression? {
        switch rule.condition {
        case .equals:
            return column.collating(.nocase) == rule.value
        case .contains:
            return column.collating(.nocase).like("%\(rule.value)%")
        case .startsWith:
            return column.collating(.nocase).like("\(rule.value)%")
        case .endsWith:
            return column.collating(.nocase).like("%\(rule.value)")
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
            guard let field = SmartField(rawValue: sortBy) else { return query }
            expression = field.column.sqlExpression
        }
        return query.order(criteria.sortAscending ? expression.asc : expression.desc)
    }
}
