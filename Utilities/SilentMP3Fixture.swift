//
// SilentMP3Fixture
//
// DEBUG-only silent MP3 fixture generator shared by iOS UI seeding and tests
// on both platforms. No binary fixtures are checked into the repository.
//

#if DEBUG
import Foundation

/// Writes a short silent MP3 with optional ID3v2.3 tags.
func makeSilentMP3(
    artist: String? = nil,
    title: String? = nil,
    album: String? = nil,
    albumArtist: String? = nil,
    composer: String? = nil,
    genre: String? = nil,
    year: String? = nil,
    yearFrame: String = "TYER",
    trackNumber: Int? = nil,
    totalTracks: Int? = nil,
    artwork: Data? = nil,
    seconds: Int = 1
) throws -> URL {
    var data = Data()
    let fields: [(String, String?)] = [
        ("TIT2", title), ("TPE1", artist), ("TALB", album),
        ("TPE2", albumArtist), ("TCOM", composer), ("TCON", genre),
        (yearFrame, year)
    ]
    let tags = buildID3TagFrames(
        fields: fields,
        trackNumber: trackNumber,
        totalTracks: totalTracks,
        artwork: artwork
    )
    appendID3HeaderIfNeeded(tags: tags, to: &data)

    // MPEG-1 Layer III frames: header 0xFF 0xFB 0x90 0x00 (128 kbps, 44.1 kHz, ~26 ms/frame).
    let frameLength = 417
    let frameCount = Int(ceil(Double(seconds) * 44_100 / 1152))
    let frameHeader: [UInt8] = [0xFF, 0xFB, 0x90, 0x00]
    for _ in 0..<frameCount {
        data.append(contentsOf: frameHeader)
        data.append(Data(count: frameLength - frameHeader.count))
    }

    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(UUID().uuidString).mp3")
    try data.write(to: url)
    return url
}

private func buildID3TagFrames(
    fields: [(String, String?)],
    trackNumber: Int?,
    totalTracks: Int?,
    artwork: Data?
) -> [Data] {
    var tags = fields.compactMap { frameID, value in
        value.map { makeID3TextFrame(frameID, $0) }
    }
    if let trackNumber {
        let trackValue = totalTracks.map { "\(trackNumber)/\($0)" } ?? "\(trackNumber)"
        tags.append(makeID3TextFrame("TRCK", trackValue))
    }
    if let artwork { tags.append(makeID3APICFrame(artwork)) }
    return tags
}

private func makeID3TextFrame(_ id: String, _ value: String) -> Data {
    let bytes = value.data(using: .isoLatin1) ?? Data()
    var frame = Data()
    frame.append(contentsOf: Array(id.utf8))
    frame.append(contentsOf: withUnsafeBytes(of: UInt32(bytes.count + 1).bigEndian, Array.init))
    frame.append(contentsOf: [0, 0, 0])
    frame.append(bytes)
    return frame
}

private func makeID3APICFrame(_ imageData: Data) -> Data {
    var payload = Data([0])
    payload.append(contentsOf: Array("image/jpeg".utf8))
    payload.append(contentsOf: [0, 3, 0])
    payload.append(imageData)

    var frame = Data()
    frame.append(contentsOf: Array("APIC".utf8))
    frame.append(contentsOf: withUnsafeBytes(of: UInt32(payload.count).bigEndian, Array.init))
    frame.append(contentsOf: [0, 0])
    frame.append(payload)
    return frame
}

private func appendID3HeaderIfNeeded(tags: [Data], to data: inout Data) {
    guard !tags.isEmpty else { return }
    let tagSize = tags.reduce(0) { $0 + $1.count }
    data.append(contentsOf: Array("ID3".utf8))
    data.append(contentsOf: [3, 0, 0])
    data.append(UInt8((tagSize >> 21) & 0x7F))
    data.append(UInt8((tagSize >> 14) & 0x7F))
    data.append(UInt8((tagSize >> 7) & 0x7F))
    data.append(UInt8(tagSize & 0x7F))
    for frame in tags { data.append(frame) }
}
#endif
