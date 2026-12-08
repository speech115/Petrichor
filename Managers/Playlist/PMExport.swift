//
// PlaylistManager class extension
//
// M3U playlist export methods.
//

import Foundation

extension PlaylistManager {
    func exportPlaylists(_ playlists: [Playlist], to directoryURL: URL) async -> BulkExportResult {
        var results: [PlaylistExportResult] = []

        for playlist in playlists {
            let filename = FilesystemUtils.sanitizeFilename(playlist.name) + ".m3u"
            let fileURL = directoryURL.appendingPathComponent(filename)
            let result = await exportSinglePlaylist(playlist, to: fileURL)
            results.append(result)
        }

        return BulkExportResult(results: results)
    }

    private func exportSinglePlaylist(_ playlist: Playlist, to fileURL: URL) async -> PlaylistExportResult {
        let tracks = playlist.tracks.isEmpty
            ? await getPlaylistTracks(playlist)
            : playlist.tracks

        let m3uContent = generateM3UContent(for: tracks)

        do {
            try FilesystemUtils.writeM3UFile(content: m3uContent, to: fileURL)
            return PlaylistExportResult(playlistName: playlist.name, error: nil)
        } catch {
            Logger.error("Failed to export '\(playlist.name)': \(error)")
            return PlaylistExportResult(playlistName: playlist.name, error: error)
        }
    }

    func generateM3UContent(for tracks: [Track]) -> String {
        var lines = [M3UFormat.header]

        for track in tracks {
            let durationSeconds = Int(track.duration)
            // A line break inside a tag would end the `#EXTINF` line and turn
            // the rest of the title into a track entry on the next import.
            let artistTitle = "\(track.artist) - \(track.title)"
                .components(separatedBy: .newlines)
                .joined(separator: " ")
            lines.append("\(M3UFormat.infoPrefix)\(durationSeconds),\(artistTitle)")
            lines.append(track.url.path)
        }

        return lines.joined(separator: M3UFormat.lineEnding)
    }
}
