//
// PerfLibraryFixtures (iOS)
//
// DEBUG-only seeding for the CI benchmark (`--perf-seed-library`): a library
// the size of the one the playlist-perf phase was tuned on, so launch, the
// long playlist and Now Playing are measured on realistic data instead of the
// three smoke-test files. 100 albums x 15 tracks (1500 silent MP3s with
// ID3 tags and a per-album JPEG cover) in `Documents/Music/Perf Library`, and
// `Documents/Petrichor-Playlists/Perf Big.m3u` with the first 1200 of them,
// which the launch reconciliation auto-imports as the "Perf Big" playlist.
//
// Idempotent: the M3U is written last, so its presence means the library is
// complete and later launches skip the generation entirely.
//

#if DEBUG
import Foundation
import UIKit

let perfSeedLibraryLaunchArgument = "--perf-seed-library"

enum PerfLibraryFixture {
    static let albumCount = 100
    static let tracksPerAlbum = 15
    static let playlistSize = 1200
    static let playlistName = "Perf Big"
    static let extraPlaylistCount = 8
    static let extraPlaylistSize = 200

    static func extraPlaylistName(_ index: Int) -> String {
        String(format: "Perf Mix %02d", index)
    }

    /// Unique per track, so a UI test can find one row by its label.
    static func title(_ index: Int) -> String {
        String(format: "Perf Song %04d", index)
    }
}

private struct PerfM3UEntry {
    let extinf: String
    let relativePath: String
}

@MainActor
func seedPerfLibraryIfNeeded() throws {
    let fileManager = FileManager.default
    let root = LibraryPathStore.libraryRoot
    let playlistsDirectory = root.appendingPathComponent("Petrichor-Playlists", isDirectory: true)
    let m3uURL = playlistsDirectory
        .appendingPathComponent(PerfLibraryFixture.playlistName)
        .appendingPathExtension("m3u")
    let lastExtraURL = playlistsDirectory
        .appendingPathComponent(PerfLibraryFixture.extraPlaylistName(PerfLibraryFixture.extraPlaylistCount))
        .appendingPathExtension("m3u")
    guard !fileManager.fileExists(atPath: m3uURL.path)
            || !fileManager.fileExists(atPath: lastExtraURL.path) else { return }

    let libraryDirectory = root
        .appendingPathComponent("Music", isDirectory: true)
        .appendingPathComponent("Perf Library", isDirectory: true)
    try fileManager.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: playlistsDirectory, withIntermediateDirectories: true)

    let allTrackEntries = try seedPerfAlbumsAndTracks(in: libraryDirectory)
    if !fileManager.fileExists(atPath: m3uURL.path) {
        try writePerfM3U(Array(allTrackEntries.prefix(PerfLibraryFixture.playlistSize)), to: m3uURL)
    }
    try seedExtraPerfPlaylists(from: allTrackEntries, in: playlistsDirectory)
}

@MainActor
private func seedPerfAlbumsAndTracks(in libraryDirectory: URL) throws -> [PerfM3UEntry] {
    let fileManager = FileManager.default
    var allTrackEntries: [PerfM3UEntry] = []
    var trackIndex = 0
    for albumIndex in 1...PerfLibraryFixture.albumCount {
        let album = String(format: "Perf Album %03d", albumIndex)
        let artist = String(format: "Perf Artist %03d", (albumIndex - 1) / 4 + 1)
        let albumDirectory = libraryDirectory.appendingPathComponent(album, isDirectory: true)
        try fileManager.createDirectory(at: albumDirectory, withIntermediateDirectories: true)
        let cover = perfCoverJPEG(hue: CGFloat(albumIndex) / CGFloat(PerfLibraryFixture.albumCount))

        for trackNumber in 1...PerfLibraryFixture.tracksPerAlbum {
            trackIndex += 1
            let title = PerfLibraryFixture.title(trackIndex)
            let fileName = String(format: "%02d %@.mp3", trackNumber, title)
            let destination = albumDirectory.appendingPathComponent(fileName)
            try ensurePerfMP3(
                at: destination,
                artist: artist,
                title: title,
                album: album,
                trackNumber: trackNumber,
                artwork: cover
            )
            allTrackEntries.append(PerfM3UEntry(
                extinf: "#EXTINF:1,\(artist) - \(title)",
                relativePath: "../Music/Perf Library/\(album)/\(fileName)"
            ))
        }
    }
    return allTrackEntries
}

private func ensurePerfMP3(
    at destination: URL,
    artist: String,
    title: String,
    album: String,
    trackNumber: Int,
    artwork: Data?
) throws {
    let fileManager = FileManager.default
    guard !fileManager.fileExists(atPath: destination.path) else { return }
    let generated = try makeSilentMP3(
        artist: artist,
        title: title,
        album: album,
        albumArtist: artist,
        genre: "Perf",
        year: "2026",
        trackNumber: trackNumber,
        totalTracks: PerfLibraryFixture.tracksPerAlbum,
        artwork: artwork
    )
    try fileManager.moveItem(at: generated, to: destination)
}

private func writePerfM3U(_ entries: [PerfM3UEntry], to url: URL) throws {
    var m3uLines = ["#EXTM3U"]
    for entry in entries {
        m3uLines.append(entry.extinf)
        m3uLines.append(entry.relativePath)
    }
    try (m3uLines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
}

private func seedExtraPerfPlaylists(from allTrackEntries: [PerfM3UEntry], in playlistsDirectory: URL) throws {
    let fileManager = FileManager.default
    // Additional realistic playlists (reusing the same 1500 MP3s) so PlaylistsTabView
    // and multi-playlist navigation exercise a realistic catalog size.
    for mixIndex in 1...PerfLibraryFixture.extraPlaylistCount {
        let mixURL = playlistsDirectory
            .appendingPathComponent(PerfLibraryFixture.extraPlaylistName(mixIndex))
            .appendingPathExtension("m3u")
        guard !fileManager.fileExists(atPath: mixURL.path) else { continue }
        let start = ((mixIndex - 1) * 150) % allTrackEntries.count
        let entries = (0..<PerfLibraryFixture.extraPlaylistSize).map { offset in
            allTrackEntries[(start + offset) % allTrackEntries.count]
        }
        try writePerfM3U(entries, to: mixURL)
    }
}

/// A 600 px cover in one hue per album: real JPEG bytes, so the scan's
/// thumbnail path and the rows' artwork decode do the work a real library
/// makes them do.
@MainActor
private func perfCoverJPEG(hue: CGFloat) -> Data? {
    let size = CGSize(width: 600, height: 600)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor(hue: hue, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
        context.fill(CGRect(origin: .zero, size: size))
        UIColor(hue: hue, saturation: 0.8, brightness: 0.4, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: size.height * 0.6, width: size.width, height: size.height * 0.4))
    }
    return image.jpegData(compressionQuality: 0.8)
}
#endif
