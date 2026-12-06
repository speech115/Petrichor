//
// DatabaseManager class extension
//
// This extension contains the track queries: Discover, the library filters, lookups by id,
// path and filename. Artwork reads live in `DMArtworkQueries`, the Home tab's entity pages,
// counts and filter items in `DMEntityQueries`.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Selects a diverse V3 Discover rotation (80% unplayed + 20% forgotten gems,
    /// capped to 1 track per primary artist and album with cross-device cooldown).
    func getDiscoverTracks(
        limit: Int = 50,
        excluding previousIds: [Int64] = [],
        populateArtwork: Bool = true,
        now: Date = Date(),
        seed: UInt64? = nil
    ) -> [Track] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT t.id, t.artist, t.album, t.path, t.play_count, t.is_favorite,
                               t.is_duplicate, t.last_played_date, e.heard_at, e.last_shown_at
                        FROM tracks t
                        LEFT JOIN discover_exposure e ON e.track_id = t.id
                        WHERE t.is_duplicate = 0 AND t.is_favorite = 0
                        """
                )
                let candidates: [DiscoverCandidate] = rows.map { row in
                    let albumRaw: String = row["album"] ?? ""
                    let albumKey = (albumRaw.isEmpty || albumRaw == "Unknown Album")
                        ? nil
                        : albumRaw.precomposedStringWithCanonicalMapping.lowercased()
                    let storedPath: String = row["path"] ?? ""
                    let folderKey = (storedPath as NSString).deletingLastPathComponent
                    return DiscoverCandidate(
                        trackId: row["id"],
                        primaryArtistKey: DiscoverSelector.primaryArtistKey(from: row["artist"] ?? ""),
                        albumKey: albumKey,
                        folderKey: folderKey,
                        playCount: row["play_count"] ?? 0,
                        isFavorite: row["is_favorite"] ?? false,
                        isDuplicate: row["is_duplicate"] ?? false,
                        lastPlayedDate: row["last_played_date"],
                        discoverHeardAt: row["heard_at"],
                        discoverLastShownAt: row["last_shown_at"]
                    )
                }

                let selectedIds = DiscoverSelector.select(
                    from: candidates,
                    limit: limit,
                    excluding: Set(previousIds),
                    now: now,
                    seed: seed
                )
                guard !selectedIds.isEmpty else { return [] }

                var tracks = try Track
                    .filter(selectedIds.contains(Track.Columns.trackId))
                    .fetchAll(db)
                let positionByID = Dictionary(uniqueKeysWithValues: selectedIds.enumerated().map { ($1, $0) })
                tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }

                if populateArtwork {
                    try populateAlbumArtworkForTracks(&tracks, db: db)
                }
                return tracks
            }
        } catch {
            Logger.error("Failed to get discover tracks: \(error)")
            return []
        }
    }

    /// Loads a saved Discover rotation in its original draw order while evicting
    /// tracks that were favorited, played, or heard (including via peer journal)
    /// after `drawnAt`.
    func getActiveDiscoverTracks(
        byIds trackIds: [Int64],
        drawnAt: Date?,
        populateArtwork: Bool = true
    ) -> [Track] {
        guard !trackIds.isEmpty else { return [] }
        do {
            return try dbQueue.read { db in
                let heardRows = try Row.fetchAll(
                    db,
                    sql: "SELECT track_id, heard_at FROM discover_exposure WHERE track_id IN (\(trackIds.map { _ in "?" }.joined(separator: ",")))",
                    arguments: StatementArguments(trackIds)
                )
                let heardByID: [Int64: Date] = heardRows.reduce(into: [:]) { dict, row in
                    if let id: Int64 = row["track_id"], let heard: Date = row["heard_at"] {
                        dict[id] = heard
                    }
                }

                var tracks = try Track
                    .filter(trackIds.contains(Track.Columns.trackId))
                    .filter(Track.Columns.isDuplicate == false)
                    .filter(Track.Columns.isFavorite == false)
                    .fetchAll(db)

                if let drawnAt {
                    tracks.removeAll { track in
                        if let lastPlayed = track.lastPlayedDate, lastPlayed > drawnAt { return true }
                        if let tid = track.trackId, let heard = heardByID[tid], heard > drawnAt { return true }
                        return false
                    }
                }

                let positionByID = Dictionary(uniqueKeysWithValues: trackIds.enumerated().map { ($1, $0) })
                tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }

                if populateArtwork {
                    try populateAlbumArtworkForTracks(&tracks, db: db)
                }
                return tracks
            }
        } catch {
            Logger.error("Failed to load active discover tracks: \(error)")
            return []
        }
    }

    /// Stamps `discover_exposure.last_shown_at` for a newly drawn rotation.
    func recordDiscoverShown(trackIds: [Int64], at date: Date = Date()) {
        guard !trackIds.isEmpty else { return }
        do {
            try dbQueue.write { db in
                for trackId in trackIds {
                    try db.execute(
                        sql: """
                            INSERT INTO discover_exposure (track_id, last_shown_at)
                            VALUES (?, ?)
                            ON CONFLICT(track_id) DO UPDATE SET
                                last_shown_at = CASE
                                    WHEN discover_exposure.last_shown_at IS NULL THEN excluded.last_shown_at
                                    ELSE MAX(discover_exposure.last_shown_at, excluded.last_shown_at)
                                END
                            """,
                        arguments: [trackId, date]
                    )
                }
            }
        } catch {
            Logger.error("Failed to record discover shown: \(error)")
        }
    }

    /// Stamps `discover_exposure.heard_at` when a track starts playing (including skips).
    func recordDiscoverHeard(trackId: Int64, at date: Date = Date()) {
        do {
            try dbQueue.write { db in
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM tracks WHERE id = ?)", arguments: [trackId]) == true else {
                    return
                }
                try db.execute(
                    sql: """
                        INSERT INTO discover_exposure (track_id, heard_at)
                        VALUES (?, ?)
                        ON CONFLICT(track_id) DO UPDATE SET
                            heard_at = CASE
                                WHEN discover_exposure.heard_at IS NULL THEN excluded.heard_at
                                ELSE MAX(discover_exposure.heard_at, excluded.heard_at)
                            END
                        """,
                    arguments: [trackId, date]
                )
            }
        } catch {
            Logger.error("Failed to record discover heard: \(error)")
        }
    }

    /// Get tracks by IDs (for loading saved discover tracks)
    func getTracks(byIds trackIds: [Int64]) -> [Track] {
        do {
            return try dbQueue.read { db in
                try Track
                    .filter(trackIds.contains(Track.Columns.trackId))
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to get tracks by IDs: \(error)")
            return []
        }
    }

    /// Get tracks by IDs with their album artwork populated, in a single read. Tracks are
    /// returned in the same order as `trackIds` (a plain `IN` fetch returns DB order), so
    /// callers building a playlist preserve the intended track order.
    func getTracksWithArtwork(byIds trackIds: [Int64]) -> [Track] {
        do {
            return try dbQueue.read { db in
                var tracks = try Track
                    .filter(trackIds.contains(Track.Columns.trackId))
                    .fetchAll(db)
                try self.populateAlbumArtworkForTracks(&tracks, db: db)

                let positionByID = Dictionary(uniqueKeysWithValues: trackIds.enumerated().map { ($1, $0) })
                tracks.sort { (positionByID[$0.trackId ?? -1] ?? .max) < (positionByID[$1.trackId ?? -1] ?? .max) }
                return tracks
            }
        } catch {
            Logger.error("Failed to get tracks with artwork by IDs: \(error)")
            return []
        }
    }
    
    /// Get total track count without loading tracks
    func getTotalTrackCount() -> Int {
        do {
            return try dbQueue.read { db in
                try applyDuplicateFilter(Track.all()).fetchCount(db)
            }
        } catch {
            Logger.error("Failed to get total track count: \(error)")
            return 0
        }
    }

    /// Get total duration of all tracks in the library
    func getTotalDuration() -> Double {
        do {
            return try dbQueue.read { db in
                let result = try applyDuplicateFilter(Track.all())
                    .select(sum(Track.Columns.duration), as: Double.self)
                    .fetchOne(db)
                
                return result ?? 0.0
            }
        } catch {
            Logger.error("Failed to get total duration: \(error)")
            return 0.0
        }
    }

    /// Get tracks by filter type and value using normalized tables
    func getTracksByFilterType(_ filterType: LibraryFilterType, value: String, albumId: Int64? = nil, populateArtwork: Bool = true) -> [Track] {
        do {
            return try dbQueue.read { db in
                var tracks: [Track] = []
                
                switch filterType {
                case .artists, .albumArtists, .composers:
                    if value == filterType.unknownPlaceholder {
                        switch filterType {
                        case .artists:
                            tracks = try Track.lightweightRequest()
                                .filter(Track.Columns.artist == value)
                                .fetchAll(db)
                        case .albumArtists:
                            tracks = try Track.lightweightRequest()
                                .filter(Track.Columns.albumArtist == value)
                                .fetchAll(db)
                        case .composers:
                            tracks = try Track.lightweightRequest()
                                .filter(Track.Columns.composer == value)
                                .fetchAll(db)
                        default:
                            return []
                        }
                    } else {
                        let normalizedSearchName = ArtistParser.normalizeArtistName(value)
                        
                        guard let artist = try Artist
                            .filter((Artist.Columns.name == value) || (Artist.Columns.normalizedName == normalizedSearchName))
                            .fetchOne(db),
                            let artistId = artist.id else {
                            return []
                        }
                        
                        let trackIds = try TrackArtist
                            .filter(TrackArtist.Columns.artistId == artistId)
                            .select(TrackArtist.Columns.trackId, as: Int64.self)
                            .fetchAll(db)
                        
                        tracks = try Track.lightweightRequest()
                            .filter(trackIds.contains(Track.Columns.trackId))
                            .fetchAll(db)
                    }
                        
                case .albums:
                    // Prefer the exact album id (titles aren't unique); fall back to title.
                    if let albumId {
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.albumId == albumId)
                            .fetchAll(db)
                    } else {
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.album == value)
                            .fetchAll(db)
                    }
                        
                case .genres:
                    if value == filterType.unknownPlaceholder {
                        // Mirror getGenreFilterItems: the Unknown bucket also covers
                        // NULL/empty genres, which `== value` alone would miss.
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.genre == nil || Track.Columns.genre == "" || Track.Columns.genre == value)
                            .fetchAll(db)
                    } else {
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.genre == value)
                            .fetchAll(db)
                    }
                        
                case .years:
                    if value == filterType.unknownPlaceholder {
                        // Mirror getYearFilterItems: the Unknown bucket also covers
                        // NULL/empty years.
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.year == nil || Track.Columns.year == "" || Track.Columns.year == value)
                            .fetchAll(db)
                    } else {
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.year == value)
                            .fetchAll(db)
                    }
                        
                case .decades:
                    if value == filterType.unknownPlaceholder {
                        // Mirror getDecadeFilterItems' Unknown Decade bucket: tracks with
                        // null/empty/unknown year, which the numeric range can't match.
                        let unknownYear = LibraryFilterType.years.unknownPlaceholder
                        tracks = try Track.lightweightRequest()
                            .filter(Track.Columns.year == nil || Track.Columns.year == "" || Track.Columns.year == unknownYear)
                            .fetchAll(db)
                    } else {
                        let decade = value.replacingOccurrences(of: "s", with: "")
                        if let decadeInt = Int(decade) {
                            let startYear = String(decadeInt)
                            let endYear = String(decadeInt + 9)
                            tracks = try Track.lightweightRequest()
                                .filter(Track.Columns.year >= startYear && Track.Columns.year <= endYear)
                                .fetchAll(db)
                        }
                    }
                }
                
                // Order results
                tracks = tracks.sorted { $0.title < $1.title }
                
                // Populate album artwork. List contexts pass `false`; visible
                // rows fetch thumbnails via ArtworkTile loaders.
                if populateArtwork {
                    try populateAlbumArtworkForTracks(&tracks, db: db)
                }
                
                return tracks
            }
        } catch {
            Logger.error("Failed to get tracks by filter type: \(error)")
            return []
        }
    }

    /// Get tracks where the filter value is contained (for multi-artist parsing)
    func getTracksByFilterTypeContaining(_ filterType: LibraryFilterType, value: String) -> [Track] {
        do {
            return try dbQueue.read { db in
                // This is specifically for multi-artist fields
                guard filterType.usesMultiArtistParsing else {
                    return getTracksByFilterType(filterType, value: value)
                }

                // Find the artist (handles normalized name matching)
                let normalizedSearchName = ArtistParser.normalizeArtistName(value)

                guard let artist = try Artist
                    .filter((Artist.Columns.name == value) || (Artist.Columns.normalizedName == normalizedSearchName))
                    .fetchOne(db),
                    let artistId = artist.id else {
                    return []
                }

                let role: String = switch filterType {
                case .artists: "artist"
                case .albumArtists: "album_artist"
                case .composers: "composer"
                default: "artist"
                }

                let trackIds = try TrackArtist
                    .filter(TrackArtist.Columns.artistId == artistId)
                    .filter(TrackArtist.Columns.role == role)
                    .select(TrackArtist.Columns.trackId, as: Int64.self)
                    .fetchAll(db)

                return try applyDuplicateFilter(Track.all())
                    .filter(trackIds.contains(Track.Columns.trackId))
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to get tracks by filter type containing: \(error)")
            return []
        }
    }

    // MARK: - Helper Methods
    
    func trackExists(withId trackId: Int64) -> Bool {
        do {
            return try dbQueue.read { db in
                try Track.filter(Track.Columns.trackId == trackId).fetchCount(db) > 0
            }
        } catch {
            Logger.error("Failed to check track existence: \(error)")
            return false
        }
    }

    /// Find a track by its file path
    func findTrackByPath(_ path: String) async -> Track? {
        let storedPath = LibraryPathStore.storedPath(for: URL(fileURLWithPath: path))
        do {
            return try await dbQueue.read { db in
                if let track = try Track
                    .filter(Track.Columns.path == storedPath)
                    .fetchOne(db) {
                    return track
                }
                return try Track
                    .filter(Track.Columns.path.collating(.nocase) == storedPath)
                    .fetchOne(db)
            }
        } catch {
            Logger.error("Failed to query track by path: \(error)")
            return nil
        }
    }

    /// Narrow M3U seam primitive: all tracks whose filename is in the list
    /// (case-insensitive), one batch read. No ambiguity policy — that lives in
    /// `M3UTrackResolver`, which owns it for both of its filename stages.
    func tracksByFilenames(_ filenames: [String]) async -> [Track] {
        do {
            return try await dbQueue.read { db in
                let lowercasedFilenames = filenames.map { $0.lowercased() }
                return try Track
                    .filter(lowercasedFilenames.contains(Track.Columns.filename.lowercased))
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to query tracks by filenames: \(error)")
            return []
        }
    }

    /// Narrow M3U seam primitive: every stored filename — the candidate pool
    /// for the renamed-file fallback (`M3UTrackResolver` resolves names against
    /// this list, then looks the winners up via `tracksByFilenames`).
    func storedFilenames() async -> [String] {
        do {
            return try await dbQueue.read { db in
                try Track
                    .select(Track.Columns.filename)
                    .asRequest(of: String.self)
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to query stored filenames: \(error)")
            return []
        }
    }

    /// The `M3UTrackResolver.Query` implementation backed by this database.
    func m3uQuery() -> M3UTrackResolver.Query {
        M3UTrackResolver.Query(
            findTrackByPath: { path in await self.findTrackByPath(path) },
            tracksByFilenames: { filenames in await self.tracksByFilenames(filenames) },
            storedFilenames: { await self.storedFilenames() }
        )
    }

    /// Apply duplicate filtering to a Track query if the user preference is enabled
    func applyDuplicateFilter(_ query: QueryInterfaceRequest<Track>) -> QueryInterfaceRequest<Track> {
        let hideDuplicates = UserDefaults.standard.bool(forKey: "hideDuplicateTracks")
        
        if hideDuplicates {
            return query.filter(Track.Columns.isDuplicate == false)
        }
        
        return query
    }
}
