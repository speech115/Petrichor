import Foundation
import Testing
@testable import Petrichor

/// The Show Info sheet's rows: which fields appear, in what order and with
/// what values. Unknown placeholders, empty strings and zero counts stay out.
@Suite("Track info fields")
struct TrackInfoFieldsTests {
    private static let url = URL(fileURLWithPath: "/Music/song.flac")

    @Test("A track with nothing known shows only its duration")
    func bareTrackShowsDuration() {
        var track = FullTrack(url: Self.url)
        track.duration = 125

        let items = TrackInfoFields.details(for: track)

        #expect(items.map(\.label) == [String(localized: "Duration")])
        #expect(items.first?.value == HelperUtils.formattedShortDuration(125))
    }

    @Test("Empty strings, zero counts and placeholders stay hidden")
    func emptyValuesStayHidden() {
        var track = FullTrack(url: Self.url)
        track.albumArtist = ""
        track.genre = ""
        track.year = ""
        track.composer = ""
        track.releaseDate = ""
        track.extendedMetadata?.conductor = ""
        track.extendedMetadata?.producer = ""
        track.extendedMetadata?.label = ""
        track.extendedMetadata?.publisher = ""
        track.extendedMetadata?.isrc = ""
        track.bpm = 0
        track.playCount = 0

        #expect(TrackInfoFields.details(for: track).map(\.label) == [String(localized: "Duration")])
    }

    @Test("Every known detail appears once, in the sheet's order")
    func fullDetailsInOrder() {
        var track = FullTrack(url: Self.url)
        track.albumArtist = "Miles Davis Quintet"
        track.trackNumber = 3
        track.totalTracks = 12
        track.discNumber = 2
        track.genre = "Jazz"
        track.year = "1959"
        track.composer = "Miles Davis"
        track.releaseDate = "1959-08-17"
        track.extendedMetadata?.conductor = "Gil Evans"
        track.extendedMetadata?.producer = "Teo Macero"
        track.extendedMetadata?.label = "Columbia"
        track.extendedMetadata?.publisher = "Jazz Horn Music"
        track.extendedMetadata?.isrc = "USSM15900113"
        track.bpm = 136
        track.playCount = 7
        track.lastPlayedDate = Date(timeIntervalSince1970: 1_800_000_000)

        let items = TrackInfoFields.details(for: track)

        #expect(items.map(\.label) == [
            String(localized: "Album Artist"), String(localized: "Duration"), String(localized: "Track"),
            String(localized: "Disc"), String(localized: "Genre"), String(localized: "Year"),
            String(localized: "Composer"), String(localized: "Release Date"), String(localized: "Conductor"),
            String(localized: "Producer"), String(localized: "Label"), String(localized: "Publisher"),
            String(localized: "ISRC"), String(localized: "BPM"), String(localized: "Play Count"),
            String(localized: "Last Played")
        ])
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.label, $0.value) })
        #expect(values[String(localized: "Track")] == String(localized: "\(3) of \(12)"))
        #expect(values[String(localized: "Disc")] == "2")
        #expect(values[String(localized: "Genre")] == "Jazz")
        #expect(values[String(localized: "BPM")] == "136")
        #expect(values[String(localized: "Play Count")] == "7")
        #expect(values[String(localized: "Last Played")]
            == Date(timeIntervalSince1970: 1_800_000_000).formatted(date: .abbreviated, time: .shortened))
    }

    @Test("File details always name the format and path; the rest only when known")
    func fileDetails() {
        var track = FullTrack(url: Self.url)
        track.bitDepth = 0
        track.fileSize = 0

        let bare = TrackInfoFields.file(for: track)
        #expect(bare.map(\.label) == [String(localized: "Format"), String(localized: "File Path")])
        #expect(bare.first?.value == "FLAC")

        track.codec = "alac"
        track.bitrate = 320
        track.sampleRate = 44_100
        track.bitDepth = 24
        track.channels = 2
        track.fileSize = 4_096
        track.dateAdded = Date(timeIntervalSince1970: 1_700_000_000)

        let full = TrackInfoFields.file(for: track)
        #expect(full.map(\.label) == [
            String(localized: "Format"), String(localized: "Codec"), String(localized: "Bitrate"),
            String(localized: "Sample Rate"), String(localized: "Bit Depth"), String(localized: "Channels"),
            String(localized: "File Size"), String(localized: "File Path"), String(localized: "Date Added")
        ])
        let values = Dictionary(uniqueKeysWithValues: full.map { ($0.label, $0.value) })
        #expect(values[String(localized: "Bitrate")] == "320 kbps")
        #expect(values[String(localized: "Bit Depth")] == String(localized: "\(24)-bit"))
        #expect(values[String(localized: "File Size")] == ByteCountFormatter.string(fromByteCount: 4_096, countStyle: .file))
    }
}
