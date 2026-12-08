//
// DatabaseManager class extension
//
// This extension contains track metadata management methods which allow for setting up parsed
// track information into track table.
//

import Foundation
import GRDB
import PetrichorCore

extension DatabaseManager {
    func applyMetadataToTrack(_ track: inout FullTrack, from metadata: TrackMetadata, at fileURL: URL) {
        applyCoreMetadata(&track, from: metadata, at: fileURL)
        applyAdditionalAndAudioMetadata(&track, from: metadata)
        _ = updateFileProperties(&track, at: fileURL)
        track.extendedMetadata = metadata.extended
    }

    private func applyCoreMetadata(_ track: inout FullTrack, from metadata: TrackMetadata, at fileURL: URL) {
        // Core fields. Filename fallback for whatever the tags left empty,
        // from the shared layer so both targets apply the same
        // `#### - Artist - Title` rule.
        let filenameFallback = FilenameMetadataFallback.parse(fileURL)
        track.title = metadata.title?.nilIfEmpty ?? filenameFallback.title
        track.artist = metadata.artist?.nilIfEmpty ?? filenameFallback.artist ?? "Unknown Artist"
        track.album = metadata.album?.nilIfEmpty ?? "Unknown Album"
        track.genre = metadata.genre?.nilIfEmpty ?? "Unknown Genre"
        track.composer = metadata.composer?.nilIfEmpty ?? "Unknown Composer"
        track.year = metadata.year?.nilIfEmpty ?? ""
        track.duration = HelperUtils.sanitizedDuration(metadata.duration)

        // Avoid storing album art in track table for tracks with albums
        // as we'll store it in albums table instead.
        let storesTrackArtwork = track.album == "Unknown Album" || track.album.isEmpty
        track.trackArtworkData = storesTrackArtwork ? metadata.artworkData : nil
    }

    private func applyAdditionalAndAudioMetadata(_ track: inout FullTrack, from metadata: TrackMetadata) {
        track.albumArtist = metadata.albumArtist
        track.trackNumber = metadata.trackNumber
        track.totalTracks = metadata.totalTracks
        track.discNumber = metadata.discNumber
        track.totalDiscs = metadata.totalDiscs
        track.rating = metadata.rating
        track.compilation = metadata.compilation
        track.releaseDate = metadata.releaseDate
        track.originalReleaseDate = metadata.originalReleaseDate
        track.bpm = metadata.bpm
        track.mediaType = metadata.mediaType

        track.sortTitle = metadata.sortTitle
        track.sortArtist = metadata.sortArtist
        track.sortAlbum = metadata.sortAlbum
        track.sortAlbumArtist = metadata.sortAlbumArtist

        track.bitrate = metadata.bitrate
        track.sampleRate = metadata.sampleRate
        track.channels = metadata.channels
        track.codec = metadata.codec
        track.bitDepth = metadata.bitDepth
        track.lossless = metadata.lossless
    }

    func updateTrackIfNeeded(_ track: inout FullTrack, with metadata: TrackMetadata, at fileURL: URL) -> Bool {
        var hasChanges = false
        merge(updateCoreMetadata(&track, with: metadata), into: &hasChanges)
        merge(updateAdditionalMetadata(&track, with: metadata), into: &hasChanges)
        merge(updateAudioProperties(&track, with: metadata), into: &hasChanges)
        merge(updateFileProperties(&track, at: fileURL), into: &hasChanges)
        track.extendedMetadata = metadata.extended
        return true
    }

    func updateCoreMetadata(_ track: inout FullTrack, with metadata: TrackMetadata) -> Bool {
        var hasChanges = false
        merge(assignIfNonEmpty(&track.title, metadata.title), into: &hasChanges)
        merge(assignIfNonEmpty(&track.artist, metadata.artist), into: &hasChanges)
        merge(assignIfNonEmpty(&track.album, metadata.album), into: &hasChanges)
        merge(assignTagField(&track.genre, metadata.genre, placeholders: ["Unknown Genre"]), into: &hasChanges)
        merge(assignTagField(&track.composer, metadata.composer, placeholders: ["", "Unknown Composer"]), into: &hasChanges)
        merge(assignTagField(&track.year, metadata.year, placeholders: ["", "Unknown Year"]), into: &hasChanges)

        let newDuration = HelperUtils.sanitizedDuration(metadata.duration)
        if newDuration > 0 && abs(newDuration - track.duration) > 0.1 {
            track.duration = newDuration
            hasChanges = true
        }
        merge(updateTrackArtwork(&track, newArtworkData: metadata.artworkData), into: &hasChanges)
        return hasChanges
    }

    private func updateTrackArtwork(_ track: inout FullTrack, newArtworkData: Data?) -> Bool {
        guard let newArtworkData else { return false }
        let shouldStoreInTrack = track.album == "Unknown Album" || track.album.isEmpty
        if shouldStoreInTrack && track.trackArtworkData != newArtworkData {
            track.trackArtworkData = newArtworkData
            return true
        }
        if !shouldStoreInTrack && track.trackArtworkData != nil {
            track.trackArtworkData = nil
            return true
        }
        return false
    }

    func updateAdditionalMetadata(_ track: inout FullTrack, with metadata: TrackMetadata) -> Bool {
        var hasChanges = false
        merge(assignIfNonEmpty(&track.albumArtist, metadata.albumArtist), into: &hasChanges)
        merge(assignIfChanged(&track.trackNumber, metadata.trackNumber), into: &hasChanges)
        merge(assignIfChanged(&track.totalTracks, metadata.totalTracks), into: &hasChanges)
        merge(assignIfChanged(&track.discNumber, metadata.discNumber), into: &hasChanges)
        merge(assignIfChanged(&track.totalDiscs, metadata.totalDiscs), into: &hasChanges)
        merge(assignIfChanged(&track.rating, metadata.rating), into: &hasChanges)
        if metadata.compilation != track.compilation {
            track.compilation = metadata.compilation
            hasChanges = true
        }
        merge(assignIfNonEmpty(&track.releaseDate, metadata.releaseDate), into: &hasChanges)
        merge(assignIfNonEmpty(&track.originalReleaseDate, metadata.originalReleaseDate), into: &hasChanges)
        merge(assignIfChanged(&track.bpm, metadata.bpm), into: &hasChanges)
        merge(assignIfNonEmpty(&track.mediaType, metadata.mediaType), into: &hasChanges)
        merge(assignIfNonEmpty(&track.sortTitle, metadata.sortTitle), into: &hasChanges)
        merge(assignIfNonEmpty(&track.sortArtist, metadata.sortArtist), into: &hasChanges)
        merge(assignIfNonEmpty(&track.sortAlbum, metadata.sortAlbum), into: &hasChanges)
        merge(assignIfNonEmpty(&track.sortAlbumArtist, metadata.sortAlbumArtist), into: &hasChanges)
        return hasChanges
    }

    func updateAudioProperties(_ track: inout FullTrack, with metadata: TrackMetadata) -> Bool {
        var hasChanges = false
        merge(assignIfChanged(&track.bitrate, metadata.bitrate), into: &hasChanges)
        merge(assignIfChanged(&track.sampleRate, metadata.sampleRate), into: &hasChanges)
        merge(assignIfChanged(&track.channels, metadata.channels), into: &hasChanges)
        merge(assignIfNonEmpty(&track.codec, metadata.codec), into: &hasChanges)
        merge(assignIfChanged(&track.bitDepth, metadata.bitDepth), into: &hasChanges)
        merge(assignIfChanged(&track.lossless, metadata.lossless), into: &hasChanges)
        return hasChanges
    }

    func updateFileProperties(_ track: inout FullTrack, at fileURL: URL) -> Bool {
        guard let attributes = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return false
        }
        var hasChanges = false
        merge(assignIfChanged(&track.fileSize, attributes.fileSize.map { Int64($0) }), into: &hasChanges)
        merge(assignIfChanged(&track.dateModified, attributes.contentModificationDate), into: &hasChanges)
        return hasChanges
    }

    private func merge(_ changed: Bool, into hasChanges: inout Bool) {
        if changed { hasChanges = true }
    }

    private func assignIfNonEmpty(_ target: inout String, _ candidate: String?) -> Bool {
        guard let candidate, !candidate.isEmpty, candidate != target else { return false }
        target = candidate
        return true
    }

    private func assignIfNonEmpty(_ target: inout String?, _ candidate: String?) -> Bool {
        guard let candidate, !candidate.isEmpty, candidate != target else { return false }
        target = candidate
        return true
    }

    private func assignTagField(_ target: inout String, _ candidate: String?, placeholders: [String]) -> Bool {
        guard let candidate, !candidate.isEmpty, placeholders.contains(target) || target != candidate else {
            return false
        }
        target = candidate
        return true
    }

    private func assignIfChanged<T: Equatable>(_ target: inout T?, _ candidate: T?) -> Bool {
        guard let candidate, candidate != target else { return false }
        target = candidate
        return true
    }
}
