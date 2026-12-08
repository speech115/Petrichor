//
// DatabaseManager class extension
//
// This extension contains the track queries: library filters, lookups by id,
// path and filename. Discover queries live in `DMDiscoverQueries`, artwork reads in `DMArtworkQueries`,
// the Home tab's entity pages, counts and filter items in `DMEntityQueries`.
//

import Foundation
import GRDB

extension DatabaseManager {
    private static let artistRoleMap: [LibraryFilterType: String] = [
        .artists: "artist",
        .albumArtists: "album_artist",
        .composers: "composer",
    ]

    private static let unknownArtistColumnMap: [LibraryFilterType: Column] = [
        .artists: Track.Columns.artist,
        .albumArtists: Track.Columns.albumArtist,
        .composers: Track.Columns.composer,
    ]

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
                var tracks = try fetchFilteredTracks(filterType, value: value, albumId: albumId, in: db)
                    .sorted { $0.title < $1.title }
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

    private func fetchFilteredTracks(
        _ filterType: LibraryFilterType,
        value: String,
        albumId: Int64?,
        in db: Database
    ) throws -> [Track] {
        switch filterType {
        case .artists, .albumArtists, .composers:
            return try fetchArtistRoleTracks(filterType, value: value, in: db)
        case .albums:
            return try fetchAlbumFilterTracks(value: value, albumId: albumId, in: db)
        case .genres:
            return try fetchGenreFilterTracks(value: value, unknownPlaceholder: filterType.unknownPlaceholder, in: db)
        case .years:
            return try fetchYearFilterTracks(value: value, unknownPlaceholder: filterType.unknownPlaceholder, in: db)
        case .decades:
            return try fetchDecadeFilterTracks(value: value, unknownPlaceholder: filterType.unknownPlaceholder, in: db)
        }
    }

    private func fetchArtistRoleTracks(_ filterType: LibraryFilterType, value: String, in db: Database) throws -> [Track] {
        if value == filterType.unknownPlaceholder {
            guard let column = Self.unknownArtistColumnMap[filterType] else { return [] }
            return try Track.lightweightRequest().filter(column == value).fetchAll(db)
        }
        let normalizedSearchName = ArtistParser.normalizeArtistName(value)
        guard let artistId = try Artist
            .filter((Artist.Columns.name == value) || (Artist.Columns.normalizedName == normalizedSearchName))
            .fetchOne(db)?.id else {
            return []
        }
        let trackIds = try TrackArtist
            .filter(TrackArtist.Columns.artistId == artistId)
            .select(TrackArtist.Columns.trackId, as: Int64.self)
            .fetchAll(db)
        return try Track.lightweightRequest().filter(trackIds.contains(Track.Columns.trackId)).fetchAll(db)
    }

    private func fetchAlbumFilterTracks(value: String, albumId: Int64?, in db: Database) throws -> [Track] {
        let predicate = albumId.map { Track.Columns.albumId == $0 } ?? (Track.Columns.album == value)
        return try Track.lightweightRequest().filter(predicate).fetchAll(db)
    }

    private func fetchGenreFilterTracks(value: String, unknownPlaceholder: String, in db: Database) throws -> [Track] {
        if value == unknownPlaceholder {
            return try Track.lightweightRequest()
                .filter(Track.Columns.genre == nil || Track.Columns.genre == "" || Track.Columns.genre == value)
                .fetchAll(db)
        }
        return try Track.lightweightRequest().filter(Track.Columns.genre == value).fetchAll(db)
    }

    private func fetchYearFilterTracks(value: String, unknownPlaceholder: String, in db: Database) throws -> [Track] {
        if value == unknownPlaceholder {
            return try Track.lightweightRequest()
                .filter(Track.Columns.year == nil || Track.Columns.year == "" || Track.Columns.year == value)
                .fetchAll(db)
        }
        return try Track.lightweightRequest().filter(Track.Columns.year == value).fetchAll(db)
    }

    private func fetchDecadeFilterTracks(value: String, unknownPlaceholder: String, in db: Database) throws -> [Track] {
        if value == unknownPlaceholder {
            let unknownYear = LibraryFilterType.years.unknownPlaceholder
            return try Track.lightweightRequest()
                .filter(Track.Columns.year == nil || Track.Columns.year == "" || Track.Columns.year == unknownYear)
                .fetchAll(db)
        }
        let decade = value.replacingOccurrences(of: "s", with: "")
        guard let decadeInt = Int(decade) else { return [] }
        return try Track.lightweightRequest()
            .filter(Track.Columns.year >= String(decadeInt) && Track.Columns.year <= String(decadeInt + 9))
            .fetchAll(db)
    }

    /// Get tracks where the filter value is contained (for multi-artist parsing)
    func getTracksByFilterTypeContaining(_ filterType: LibraryFilterType, value: String) -> [Track] {
        do {
            return try dbQueue.read { db in
                guard filterType.usesMultiArtistParsing,
                      let role = Self.artistRoleMap[filterType] else {
                    return getTracksByFilterType(filterType, value: value)
                }

                let normalizedSearchName = ArtistParser.normalizeArtistName(value)
                guard let artistId = try Artist
                    .filter((Artist.Columns.name == value) || (Artist.Columns.normalizedName == normalizedSearchName))
                    .fetchOne(db)?.id else {
                    return []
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

    /// Find a track by its file path, falling back across NFC/NFD Unicode
    /// canonical forms so M3U entries match paths stored with decomposed Cyrillic.
    func findTrackByPath(_ path: String) async -> Track? {
        let storedPath = LibraryPathStore.storedPath(for: URL(fileURLWithPath: path))
        let candidates = canonicalPathVariants(for: storedPath)
        do {
            return try await dbQueue.read { db in
                if let exact = try Track.filter(Track.Columns.path == storedPath).fetchOne(db) {
                    return exact
                }
                for candidate in candidates where candidate != storedPath {
                    if let track = try Track.filter(Track.Columns.path == candidate).fetchOne(db) {
                        return track
                    }
                }
                for candidate in candidates {
                    if let track = try Track.filter(Track.Columns.path.collating(.nocase) == candidate).fetchOne(db) {
                        return track
                    }
                }
                return nil
            }
        } catch {
            Logger.error("Failed to query track by path: \(error)")
            return nil
        }
    }

    /// Narrow M3U seam primitive: all tracks whose filename is in the list (case-insensitive).
    func tracksByFilenames(_ filenames: [String]) async -> [Track] {
        do {
            return try await dbQueue.read { db in
                let lowercasedFilenames = Array(Set(
                    filenames.flatMap { Self.canonicalVariants(for: $0.lowercased()) }
                ))
                return try Track
                    .filter(lowercasedFilenames.contains(Track.Columns.filename.lowercased))
                    .fetchAll(db)
            }
        } catch {
            Logger.error("Failed to query tracks by filenames: \(error)")
            return []
        }
    }

    private func canonicalPathVariants(for path: String) -> [String] {
        Self.canonicalVariants(for: path)
    }

    private static func canonicalVariants(for value: String) -> [String] {
        var variants = [value]
        let nfc = value.precomposedStringWithCanonicalMapping
        if nfc != value { variants.append(nfc) }
        let nfd = value.decomposedStringWithCanonicalMapping
        if nfd != value && nfd != nfc { variants.append(nfd) }
        return variants
    }

    /// Narrow M3U seam primitive: every stored filename — the candidate pool for renamed-file fallback.
    func storedFilenames() async -> [String] {
        do {
            return try await dbQueue.read { db in
                try Track.select(Track.Columns.filename).asRequest(of: String.self).fetchAll(db)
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
        if UserDefaults.standard.bool(forKey: "hideDuplicateTracks") {
            return query.filter(Track.Columns.isDuplicate == false)
        }
        return query
    }
}
