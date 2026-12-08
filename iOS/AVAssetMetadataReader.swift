//
// AVAssetMetadataReader
//
// iOS `MetadataReader` built on AVFoundation. Reads ID3/MP3 tags and audio
// properties via AVURLAsset; the MP3-only scope keeps the mapping surface small.
//

import AVFoundation
import Foundation
import PetrichorCore

struct AVAssetMetadataReader: MetadataReader {
    /// MP3 is the only format the iOS port plays.
    static var supportedFileExtensions: [String] {
        ["mp3"]
    }

    func extractMetadata(
        from url: URL,
        externalArtwork: Data?,
        artworkCache: ArtworkCompressionCache?
    ) async -> TrackMetadata {
        var metadata = TrackMetadata(url: url)
        let asset = AVURLAsset(url: url)

        do {
            let (metadataItems, duration, audioTrack) = try await (
                asset.load(.metadata),
                asset.load(.duration),
                asset.loadTracks(withMediaType: .audio).first
            )

            await map(metadataItems, into: &metadata)
            await applyValidatedDuration(duration, url: url, into: &metadata)
            if let audioTrack {
                await applyAudioProperties(from: audioTrack, url: url, into: &metadata)
            }
            metadata.lossless = MetadataMapping.isTrackLossless(
                codec: metadata.codec,
                fileExtension: url.pathExtension,
                fallback: nil
            )
        } catch {
            Logger.error("Failed to load metadata for \(url.lastPathComponent): \(error.localizedDescription)")
        }

        // Artwork: prefer the embedded front cover, fall back to external.
        if metadata.artworkData == nil, let externalArtwork {
            metadata.artworkData = externalArtwork
        }

        return metadata
    }

    private func applyValidatedDuration(_ duration: CMTime, url: URL, into metadata: inout TrackMetadata) async {
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return }
        metadata.duration = await MetadataMapping.validatedDuration(
            seconds,
            codec: metadata.codec,
            url: url,
            sourceName: "AVAsset"
        )
    }

    private func applyAudioProperties(from audioTrack: AVAssetTrack, url: URL, into metadata: inout TrackMetadata) async {
        do {
            let (dataRate, formatDescriptions) = try await (
                audioTrack.load(.estimatedDataRate),
                audioTrack.load(.formatDescriptions)
            )
            if dataRate > 0 {
                // AVAsset reports bytes/sec; Petrichor stores and displays kbps.
                metadata.bitrate = Int((dataRate * 8) / 1000)
            }
            if let formatDescription = formatDescriptions.first {
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee {
                    if asbd.mSampleRate > 0 { metadata.sampleRate = Int(asbd.mSampleRate) }
                    if asbd.mChannelsPerFrame > 0 { metadata.channels = Int(asbd.mChannelsPerFrame) }
                }
                metadata.codec = Self.codecName(for: formatDescription.mediaSubType)
            }
        } catch {
            Logger.warning("Failed to read audio properties for \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: - Mapping

    private func map(_ items: [AVMetadataItem], into metadata: inout TrackMetadata) async {
        var byKey: [String: AVMetadataItem] = [:]
        for item in items {
            guard let key = item.commonKey?.rawValue ?? item.identifier?.rawValue else { continue }
            if byKey[key] == nil { byKey[key] = item }
        }

        await mapTextTags(from: items, into: &metadata)
        await mapDateTags(from: items, byKey: byKey, into: &metadata)
        await mapTrackAndArtworkTags(from: items, into: &metadata)
    }

    private func mapTextTags(from items: [AVMetadataItem], into metadata: inout TrackMetadata) async {
        let url = metadata.url
        metadata.title = await loadString(for: .commonKeyTitle, in: items, url: url)
        metadata.artist = await loadString(for: .commonKeyArtist, in: items, url: url)
        metadata.album = await loadString(for: .commonKeyAlbumName, in: items, url: url)
        metadata.albumArtist = await loadTag(
            commonKey: AVMetadataKey(rawValue: "albumArtist"),
            rawKeys: ["©ART", "TPE2"],
            in: items,
            url: url
        )
        metadata.composer = await loadTag(
            commonKey: AVMetadataKey(rawValue: "composer"),
            rawKeys: ["©wrt", "TCOM"],
            in: items,
            url: url
        )
        metadata.genre = await loadTag(
            commonKey: AVMetadataKey(rawValue: "genre"),
            rawKeys: ["©gen", "TCON", "gnre"],
            in: items,
            url: url
        )
    }

    private func mapDateTags(
        from items: [AVMetadataItem],
        byKey: [String: AVMetadataItem],
        into metadata: inout TrackMetadata
    ) async {
        let url = metadata.url
        if let yearItem = byKey[AVMetadataIdentifier.id3MetadataYear.rawValue] {
            let value = await Self.loggedLoad(tag: "year", url: url) { try await yearItem.load(.value) }
            metadata.year = Self.extractStringValue(value)
            metadata.releaseDate = metadata.year
        } else if let dateItem = byKey[AVMetadataIdentifier.id3MetadataRecordingTime.rawValue]
                    ?? items.first(where: { $0.commonKey == .commonKeyCreationDate }) {
            // ID3v2.4 keeps the year in TDRC, which AVFoundation gives no common key.
            let dateString = await Self.loggedLoad(tag: "creationDate", url: url) { try await dateItem.load(.stringValue) }
            let cleaned = dateString?.nilIfEmpty
            metadata.releaseDate = cleaned
            metadata.year = MetadataMapping.year(fromDateString: cleaned ?? "")
        }
    }

    private func mapTrackAndArtworkTags(from items: [AVMetadataItem], into metadata: inout TrackMetadata) async {
        let url = metadata.url
        if let trackNumberItem = items.first(where: { $0.identifier == .id3MetadataTrackNumber }) {
            let trackInfo = await Self.trackNumberInfo(from: trackNumberItem, url: url)
            metadata.trackNumber = trackInfo.number
            metadata.totalTracks = trackInfo.total
        }

        if let artworkItem = items.first(where: { $0.commonKey == .commonKeyArtwork }) {
            // Representation fallbacks: `.dataValue` often throws on files that
            // still carry artwork under `.value`. Intermediate misses stay
            // silent; only the last attempt logs a real decode failure.
            var data = try? await artworkItem.load(.dataValue)
            if data == nil {
                data = await Self.loggedLoad(tag: "artwork", url: url) {
                    try await artworkItem.load(.value)
                } as? Data
            }
            if let data {
                metadata.artworkData = await MetadataMapping.compressedArtwork(
                    from: data,
                    source: url.lastPathComponent,
                    cache: nil
                )
            }
        }
    }

    private func loadTag(
        commonKey: AVMetadataKey,
        rawKeys: [String],
        in items: [AVMetadataItem],
        url: URL
    ) async -> String? {
        if let match = await loadString(for: commonKey, in: items, url: url) {
            return match
        }
        return await loadString(forRawKeys: rawKeys, in: items, url: url)
    }

    private func loadString(for commonKey: AVMetadataKey, in items: [AVMetadataItem], url: URL) async -> String? {
        guard let item = items.first(where: { $0.commonKey == commonKey }) else { return nil }
        let value = await Self.loggedLoad(tag: commonKey.rawValue, url: url) { try await item.load(.value) }
        return Self.extractStringValue(value)
    }

    private func loadString(forRawKeys keys: [String], in items: [AVMetadataItem], url: URL) async -> String? {
        for key in keys {
            guard let item = items.first(where: { ($0.key as? String)?.lowercased() == key.lowercased() }) else {
                continue
            }
            let value = await Self.loggedLoad(tag: key, url: url) { try await item.load(.value) }
            if let string = Self.extractStringValue(value) {
                return string
            }
        }
        return nil
    }

    private static func extractStringValue(_ value: (any NSCopying & NSObjectProtocol)?) -> String? {
        if let string = value as? String {
            return string.isEmpty ? nil : string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    /// Loads an item's property, treating a missing value as expected
    /// (returns `nil` silently — most tags on most files are simply absent)
    /// and a thrown error as diagnostic-worthy (logs, then returns `nil`).
    private static func loggedLoad<Value>(
        tag: String,
        url: URL,
        _ load: () async throws -> Value?
    ) async -> Value? {
        do {
            return try await load()
        } catch {
            Logger.warning("Failed to load \(tag) tag for \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    private static func trackNumberInfo(from item: AVMetadataItem, url: URL) async -> (number: Int?, total: Int?) {
        // TRCK is a text frame ("3" or "3/12"), so try the text forms first.
        // The `.dataValue` path below is a fallback for files whose value
        // AVFoundation only surfaces as raw bytes.
        if let string = await loggedLoad(tag: "trackNumber", url: url, { try await item.load(.stringValue) }),
           let parsed = MetadataMapping.trackNumber(from: string) {
            return (parsed.number, parsed.total)
        }
        if let number = try? await item.load(.numberValue), number.intValue > 0 {
            return (number.intValue, nil)
        }
        if let data = try? await item.load(.dataValue),
           let parsed = MetadataMapping.trackNumber(fromID3TextFrame: data) {
            return (parsed.number, parsed.total)
        }
        return (nil, nil)
    }

    private static func codecName(for subtype: CMFormatDescription.MediaSubType) -> String {
        switch subtype.rawValue {
        case kAudioFormatMPEGLayer3:
            return "mp3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            return "aac"
        case kAudioFormatLinearPCM:
            return "pcm"
        default:
            return "unknown"
        }
    }
}
