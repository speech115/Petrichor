//
//  DMDuplicateDetection.swift
//  Petrichor
//
//  Duplicate track grouping and incremental marking updates for DatabaseManager.
//

import Foundation
import GRDB

private struct DuplicateMarking: Equatable {
    var isDuplicate = false
    var primaryId: Int64?
    var groupId: String?
}

extension DatabaseManager {
    /// Detect and mark duplicate tracks in the library
    func detectAndMarkDuplicates() async {
        do {
            try await dbQueue.write { db in
                // Only rows whose marking changes are written. Artwork BLOBs live
                // in the track row, so a blanket UPDATE rewrote the whole table
                // (and fired the FTS trigger per row) on every hourly scan.
                let current = try fetchCurrentDuplicateMarkings(in: db)
                let desired = try computeDesiredDuplicateMarkings(in: db)
                try applyDuplicateMarkingChanges(current: current, desired: desired, in: db)
                try logDuplicateSummary(in: db)
            }
        } catch {
            Logger.error("Failed to detect duplicates: \(error)")
        }
    }

    private func fetchCurrentDuplicateMarkings(in db: Database) throws -> [Int64: DuplicateMarking] {
        var current: [Int64: DuplicateMarking] = [:]
        let rows = try Row.fetchCursor(
            db,
            sql: "SELECT id, is_duplicate, primary_track_id, duplicate_group_id FROM tracks"
        )
        while let row = try rows.next() {
            current[row[0]] = DuplicateMarking(
                isDuplicate: row[1],
                primaryId: row[2],
                groupId: row[3]
            )
        }
        return current
    }

    private func computeDesiredDuplicateMarkings(in db: Database) throws -> [Int64: DuplicateMarking] {
        let allTracks = try Track.select(Track.lightweightSelection).fetchAll(db)
        var desired: [Int64: DuplicateMarking] = [:]

        for tracks in TrackDeduplication.duplicateGroups(from: allTracks) {
            let fullTracks = try tracks.compactMap { track -> FullTrack? in
                guard let trackId = track.trackId else { return nil }
                return try FullTrack.filter(FullTrack.Columns.trackId == trackId).fetchOne(db)
            }

            // Sort by quality score (highest first); id breaks ties so
            // the primary doesn't flip between scans.
            let sortedTracks = fullTracks.sorted {
                ($0.qualityScore, -($0.trackId ?? 0)) > ($1.qualityScore, -($1.trackId ?? 0))
            }
            guard let primaryId = sortedTracks.first?.trackId else { continue }
            // Stable across scans, so unchanged groups aren't rewritten
            let groupId = String(primaryId)

            for fullTrack in sortedTracks {
                guard let trackId = fullTrack.trackId else { continue }
                desired[trackId] = trackId == primaryId
                    ? DuplicateMarking(groupId: groupId)
                    : DuplicateMarking(isDuplicate: true, primaryId: primaryId, groupId: groupId)
            }
        }
        return desired
    }

    private func applyDuplicateMarkingChanges(
        current: [Int64: DuplicateMarking],
        desired: [Int64: DuplicateMarking],
        in db: Database
    ) throws {
        for (trackId, marking) in current {
            let target = desired[trackId] ?? DuplicateMarking()
            guard marking != target else { continue }
            try db.execute(
                sql: "UPDATE tracks SET is_duplicate = ?, primary_track_id = ?, duplicate_group_id = ? WHERE id = ?",
                arguments: [target.isDuplicate, target.primaryId, target.groupId, trackId]
            )
        }
    }

    private func logDuplicateSummary(in db: Database) throws {
        let duplicateCount = try Track.filter(Track.Columns.isDuplicate == true).fetchCount(db)
        let groupCount = try Track
            .select(Column("duplicate_group_id"), as: String?.self)
            .distinct()
            .filter(Column("duplicate_group_id") != nil)
            .fetchCount(db)
        Logger.info("Duplicate detection complete: \(duplicateCount) duplicates found in \(groupCount) groups")
    }
}
