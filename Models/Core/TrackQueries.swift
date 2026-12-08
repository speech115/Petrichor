//
//  TrackQueries.swift
//  Petrichor
//
//  Database query helpers, full-track loading, and track-number validation for Track.
//

import Foundation
import GRDB

extension Track {
    static func == (lhs: Track, rhs: Track) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Audio Format

extension Track: AudioFormatDescribing {}

// MARK: - Helper Methods

extension Track {
    /// Computed property for artwork
    var artworkData: Data? {
        albumArtworkData
    }

    /// The artwork a list row should render when already attached to the track.
    var displayArtwork: Data? {
        albumArtworkThumbnail ?? albumArtworkData
    }

    var sortableLastPlayedDate: Date {
        lastPlayedDate ?? .distantPast
    }

    func withFavoriteStatus(_ isFavorite: Bool) -> Track {
        var copy = self
        copy.isFavorite = isFavorite
        copy.dateFavorited = isFavorite ? Date() : nil
        return copy
    }

    /// Queue and list-context copies must not carry artwork payloads.
    func withoutArtwork() -> Track {
        var copy = self
        copy.albumArtworkData = nil
        copy.albumArtworkThumbnail = nil
        return copy
    }
}

// MARK: - Database Query Helpers

extension Track {
    /// Fetch only the columns needed for lightweight Track
    static var lightweightSelection: [Column] {
        [
            Columns.trackId,
            Columns.folderId,
            Columns.path,
            Columns.title,
            Columns.artist,
            Columns.album,
            Columns.composer,
            Columns.genre,
            Columns.year,
            Columns.duration,
            Columns.format,
            Columns.lossless,
            Columns.codec,
            Columns.bitrate,
            Columns.sampleRate,
            Columns.channels,
            Columns.dateAdded,
            Columns.isFavorite,
            Columns.dateFavorited,
            Columns.playCount,
            Columns.lastPlayedDate,
            Columns.albumArtist,
            Columns.trackNumber,
            Columns.discNumber,
            Columns.albumId,
            Columns.isDuplicate
        ]
    }

    /// Request for fetching lightweight tracks
    static func lightweightRequest() -> QueryInterfaceRequest<Track> {
        let request = Track.all()
        if UserDefaults.standard.bool(forKey: "hideDuplicateTracks") {
            return request.filter(Columns.isDuplicate == false)
        }
        return request
    }
}

// MARK: - Duplicate Detection

extension Track {
    /// Generate a canonical key for duplicate detection
    var duplicateKey: String {
        TrackDeduplication.canonicalKey(for: self)
    }
}

// MARK: - Full Track Loading

extension Track {
    /// Async version for fetching FullTrack
    /// - Parameter dbQueue: A database reader (a `DatabaseQueue` or `DatabasePool`)
    /// - Returns: FullTrack with all metadata, or nil if not found
    func fullTrack(using dbQueue: any DatabaseReader) async throws -> FullTrack? {
        guard let trackId = trackId else { return nil }

        return try await dbQueue.read { db in
            try FullTrack
                .filter(FullTrack.Columns.trackId == trackId)
                .fetchOne(db)
        }
    }
}

// MARK: - Album Track Numbers

extension Track {
    /// Whether the tags' track numbers can number an album's tracks: every
    /// track has one, none repeats within a disc, and none is above 40.
    /// Files downloaded from services often carry their position in a source
    /// playlist instead (77, 470), which must not show as track numbers.
    static func hasPlausibleTrackNumbers(_ tracks: [Track]) -> Bool {
        // Fixed 40 cap without tagged track total; read `total_tracks` if longer real albums show up.
        var seen = Set<[Int]>()
        for track in tracks {
            guard let number = track.trackNumber, (1...40).contains(number),
                  seen.insert([track.discNumber ?? 1, number]).inserted else { return false }
        }
        return true
    }
}
