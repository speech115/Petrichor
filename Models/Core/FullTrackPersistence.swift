//
//  FullTrackPersistence.swift
//  Petrichor
//
//  GRDB record mapping, lightweight conversion, and audio quality scoring for FullTrack.
//

import Foundation
import GRDB

extension FullTrack {
    // MARK: - FetchableRecord

    init(row: Row) throws {
        let path: String = row[Columns.path]
        self.url = LibraryPathStore.url(fromStored: path, directoryHint: .notDirectory)
        self.format = row[Columns.format]
        self.trackId = row[Columns.trackId]
        self.folderId = row[Columns.folderId]
        self.title = row[Columns.title]
        self.artist = row[Columns.artist]
        self.album = row[Columns.album]
        self.composer = row[Columns.composer]
        self.genre = row[Columns.genre]
        self.year = row[Columns.year]
        self.duration = HelperUtils.sanitizedDuration(row[Columns.duration])
        self.trackArtworkData = row[Columns.trackArtworkData]
        self.dateAdded = row[Columns.dateAdded]
        self.isFavorite = row[Columns.isFavorite]
        self.dateFavorited = row[Columns.dateFavorited]
        self.playCount = row[Columns.playCount]
        self.lastPlayedDate = row[Columns.lastPlayedDate]

        decodeMetadataColumns(from: row)
        decodeAudioAndFileColumns(from: row)
    }

    private mutating func decodeMetadataColumns(from row: Row) {
        albumArtist = row[Columns.albumArtist]
        trackNumber = row[Columns.trackNumber]
        totalTracks = row[Columns.totalTracks]
        discNumber = row[Columns.discNumber]
        totalDiscs = row[Columns.totalDiscs]
        rating = row[Columns.rating]
        compilation = row[Columns.compilation] ?? false
        releaseDate = row[Columns.releaseDate]
        originalReleaseDate = row[Columns.originalReleaseDate]
        bpm = row[Columns.bpm]
        mediaType = row[Columns.mediaType]
        sortTitle = row[Columns.sortTitle]
        sortArtist = row[Columns.sortArtist]
        sortAlbum = row[Columns.sortAlbum]
        sortAlbumArtist = row[Columns.sortAlbumArtist]
        albumId = row[Columns.albumId]
        let extendedMetadataJSON: String? = row[Columns.extendedMetadata]
        extendedMetadata = ExtendedMetadata.fromJSON(extendedMetadataJSON)
    }

    private mutating func decodeAudioAndFileColumns(from row: Row) {
        bitrate = row[Columns.bitrate]
        sampleRate = row[Columns.sampleRate]
        channels = row[Columns.channels]
        codec = row[Columns.codec]
        bitDepth = row[Columns.bitDepth]
        lossless = row[Columns.lossless]
        fileSize = row[Columns.fileSize]
        dateModified = row[Columns.dateModified]
        isDuplicate = row[Columns.isDuplicate] ?? false
        primaryTrackId = row[Columns.primaryTrackId]
        duplicateGroupId = row[Columns.duplicateGroupId]
    }

    // MARK: - PersistableRecord

    func encode(to container: inout PersistenceContainer) throws {
        encodeCoreColumns(to: &container)
        encodeAdditionalAndAudioColumns(to: &container)
    }

    private func encodeCoreColumns(to container: inout PersistenceContainer) {
        container[Columns.trackId] = trackId
        container[Columns.folderId] = folderId
        container[Columns.path] = LibraryPathStore.storedPath(for: url)
        container[Columns.filename] = url.lastPathComponent
        container[Columns.title] = title
        container[Columns.artist] = artist
        container[Columns.album] = album
        container[Columns.composer] = composer
        container[Columns.genre] = genre
        container[Columns.year] = year
        container[Columns.duration] = duration
        container[Columns.format] = format
        container[Columns.dateAdded] = dateAdded ?? Date()
        container[Columns.trackArtworkData] = trackArtworkData
        container[Columns.isFavorite] = isFavorite
        container[Columns.dateFavorited] = dateFavorited
        container[Columns.playCount] = playCount
        container[Columns.lastPlayedDate] = lastPlayedDate
    }

    private func encodeAdditionalAndAudioColumns(to container: inout PersistenceContainer) {
        container[Columns.albumArtist] = albumArtist
        container[Columns.trackNumber] = trackNumber
        container[Columns.totalTracks] = totalTracks
        container[Columns.discNumber] = discNumber
        container[Columns.totalDiscs] = totalDiscs
        container[Columns.rating] = rating
        container[Columns.compilation] = compilation
        container[Columns.releaseDate] = releaseDate
        container[Columns.originalReleaseDate] = originalReleaseDate
        container[Columns.bpm] = bpm
        container[Columns.mediaType] = mediaType
        container[Columns.bitrate] = bitrate
        container[Columns.sampleRate] = sampleRate
        container[Columns.channels] = channels
        container[Columns.codec] = codec
        container[Columns.bitDepth] = bitDepth
        container[Columns.lossless] = lossless
        container[Columns.fileSize] = fileSize
        container[Columns.dateModified] = dateModified
        container[Columns.isDuplicate] = isDuplicate
        container[Columns.primaryTrackId] = primaryTrackId
        container[Columns.duplicateGroupId] = duplicateGroupId
        container[Columns.sortTitle] = sortTitle
        container[Columns.sortArtist] = sortArtist
        container[Columns.sortAlbum] = sortAlbum
        container[Columns.sortAlbumArtist] = sortAlbumArtist
        container[Columns.albumId] = albumId
        container[Columns.extendedMetadata] = extendedMetadata?.toJSON()
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        trackId = inserted.rowID
    }

    // MARK: - Equatable & Hashable

    static func == (lhs: FullTrack, rhs: FullTrack) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    // MARK: - Quality Scoring

    private struct LossyScoreRule {
        let tiers: [(minBitrate: Int, score: Int)]
        let fallback: Int
    }

    private static let lossyScoreRules: [String: LossyScoreRule] = [
        "mp3": LossyScoreRule(tiers: [(320, 800), (256, 600), (192, 400)], fallback: 200),
        "aac": LossyScoreRule(tiers: [(256, 700), (192, 500)], fallback: 300),
        "m4a": LossyScoreRule(tiers: [(256, 700), (192, 500)], fallback: 300),
        "ogg": LossyScoreRule(tiers: [(192, 600)], fallback: 400),
        "opus": LossyScoreRule(tiers: [(128, 650)], fallback: 450),
        "oga": LossyScoreRule(tiers: [(128, 650)], fallback: 450),
        "mpc": LossyScoreRule(tiers: [(192, 600)], fallback: 400),
        "spx": LossyScoreRule(tiers: [], fallback: 300)
    ]

    /// Calculate a quality score for duplicate detection (higher = better quality).
    var qualityScore: Int {
        formatQualityScore() + metadataQualityScore() + audioSpecQualityScore()
    }

    private func formatQualityScore() -> Int {
        let formatExtension = format.lowercased()
        if isLossless {
            return (formatExtension == "dsf" || formatExtension == "dff") ? 1200 : 1000
        }
        guard let rule = Self.lossyScoreRules[formatExtension] else { return 100 }
        let bitrateValue = bitrate ?? 0
        return rule.tiers.first { bitrateValue >= $0.minBitrate }?.score ?? rule.fallback
    }

    private func metadataQualityScore() -> Int {
        let requiredFields = [
            (title, "Unknown Title"),
            (artist, "Unknown Artist"),
            (album, "Unknown Album")
        ]
        var score = requiredFields.filter { !$0.0.isEmpty && $0.0 != $0.1 }.count * 50
        let optionalChecks = [albumArtist != nil, trackNumber != nil, year != "Unknown Year"]
        score += optionalChecks.filter(\.self).count * 25
        if artworkData != nil { score += 100 }
        return score
    }

    private func audioSpecQualityScore() -> Int {
        var score = 0
        if let sampleRate {
            score += sampleRate >= 96000 ? 100 : (sampleRate >= 48000 ? 50 : 0)
        }
        if let bitDepth, bitDepth >= 24 { score += 50 }
        return score
    }
}

extension FullTrack: AudioFormatDescribing {}
