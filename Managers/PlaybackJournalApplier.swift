//
// PlaybackJournalApplier
//
// Applies the other device's journal (`PlaybackJournalFiles.inbox`): match
// events to library rows by path suffix, mutate play counts / favorites, and
// advance the cursor in the same DB write so a re-import is a no-op.
//

import Foundation
import GRDB

enum PlaybackJournalApplier {
    typealias Summary = PlaybackJournalApplyResult

    /// Applies journal events from `fileURL` against `databaseManager`.
    /// `localJournalURL` is this device's own journal: a favorite toggled here
    /// after the peer's event keeps the local value. Cursor and track
    /// mutations share one write transaction.
    static func apply(
        fileURL: URL,
        localJournalURL: URL? = nil,
        databaseManager: DatabaseManager
    ) throws -> Summary {
        let events = try PlaybackJournalCodec.decodeLines(
            String(contentsOf: fileURL, encoding: .utf8)
        )
        let localFavoriteChanges = latestFavoriteChanges(in: localJournalURL)

        return try databaseManager.dbQueue.write { db in
            let cursor = try Date.fetchOne(
                db,
                sql: "SELECT applied_through FROM playback_journal_cursor WHERE singleton = 1"
            )
            // Runs on every foregrounding; without new events skip reading the library.
            guard events.contains(where: { event in cursor.map { event.timestamp > $0 } ?? true }) else {
                return Summary(applied: 0, skipped: 0, cursor: cursor)
            }

            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, t.path, t.play_count, t.is_favorite, t.date_favorited, t.last_played_date,
                           e.heard_at, e.last_shown_at
                    FROM tracks t
                    LEFT JOIN discover_exposure e ON e.track_id = t.id
                    """
            )
            let ids: [Int64] = rows.map { $0["id"] }
            let before = rows.map { row in
                PlaybackJournalTrackState(
                    path: row["path"],
                    playCount: row["play_count"],
                    isFavorite: row["is_favorite"],
                    dateFavorited: row["date_favorited"],
                    lastPlayedDate: row["last_played_date"],
                    localFavoriteChange: localFavoriteChanges[row["path"] as String],
                    discoverHeardAt: row["heard_at"],
                    discoverLastShownAt: row["last_shown_at"]
                )
            }

            var states = before
            let result = PlaybackJournalApply.apply(events: events, to: &states, cursor: cursor)

            for index in states.indices where states[index] != before[index] {
                let state = states[index]
                let prior = before[index]
                let trackChanged = state.playCount != prior.playCount
                    || state.isFavorite != prior.isFavorite
                    || state.dateFavorited != prior.dateFavorited
                    || state.lastPlayedDate != prior.lastPlayedDate
                if trackChanged {
                    try Track
                        .filter(Track.Columns.trackId == ids[index])
                        .updateAll(db, [
                            Track.Columns.playCount.set(to: state.playCount),
                            Track.Columns.isFavorite.set(to: state.isFavorite),
                            Track.Columns.dateFavorited.set(to: state.dateFavorited),
                            Track.Columns.lastPlayedDate.set(to: state.lastPlayedDate),
                        ])
                }
                if state.discoverHeardAt != prior.discoverHeardAt
                    || state.discoverLastShownAt != prior.discoverLastShownAt {
                    try db.execute(
                        sql: """
                            INSERT INTO discover_exposure (track_id, last_shown_at, heard_at)
                            VALUES (?, ?, ?)
                            ON CONFLICT(track_id) DO UPDATE SET
                                last_shown_at = CASE
                                    WHEN excluded.last_shown_at IS NULL THEN discover_exposure.last_shown_at
                                    WHEN discover_exposure.last_shown_at IS NULL THEN excluded.last_shown_at
                                    ELSE MAX(discover_exposure.last_shown_at, excluded.last_shown_at)
                                END,
                                heard_at = CASE
                                    WHEN excluded.heard_at IS NULL THEN discover_exposure.heard_at
                                    WHEN discover_exposure.heard_at IS NULL THEN excluded.heard_at
                                    ELSE MAX(discover_exposure.heard_at, excluded.heard_at)
                                END
                            """,
                        arguments: [ids[index], state.discoverLastShownAt, state.discoverHeardAt]
                    )
                }
            }

            if let newCursor = result.cursor {
                try db.execute(
                    sql: """
                    INSERT INTO playback_journal_cursor (singleton, applied_through) VALUES (1, ?)
                    ON CONFLICT(singleton) DO UPDATE SET applied_through = excluded.applied_through
                    """,
                    arguments: [newCursor]
                )
            }

            return result
        }
    }

    /// Latest favorite event per stored path. An unreadable own journal only
    /// drops the conflict check; it must not stop the peer's events.
    private static func latestFavoriteChanges(in fileURL: URL?) -> [String: Date] {
        guard let fileURL,
              let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let events = try? PlaybackJournalCodec.decodeLines(text)
        else { return [:] }
        var latest: [String: Date] = [:]
        for case .favorite(let path, _, let at) in events {
            latest[path] = max(latest[path] ?? at, at)
        }
        return latest
    }
}
