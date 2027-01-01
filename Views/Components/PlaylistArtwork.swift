import Foundation

/// The artwork a playlist row or tile shows on macOS.
enum PlaylistArtwork: Equatable {
    case data(Data)
    case cover(PlaylistCover)

    /// The pinned cover, saved artwork or cached collage; nil when there is none yet.
    init?(of playlist: Playlist) {
        if let data = playlist.artworkData {
            self = .data(data)
        } else if let cover = PlaylistCover.of(playlist) {
            self = .cover(cover)
        } else {
            return nil
        }
    }

    /// When there is no pinned cover or cached collage, build a 4-tile collage
    /// from preview tracks (same idea as iOS `PlaylistsTabView`).
    static func resolvingCollage(for playlist: Playlist, database: DatabaseManager) async -> PlaylistArtwork? {
        if let artwork = PlaylistArtwork(of: playlist) { return artwork }

        var playlist = playlist
        var previews = database.getPlaylistPreviewTracks(playlist, limit: 4)
        for index in previews.indices where previews[index].albumArtworkData == nil {
            previews[index].albumArtworkData = database.getArtworkData(
                albumId: previews[index].albumId,
                trackId: previews[index].trackId
            )
        }
        guard previews.contains(where: { $0.albumArtworkData != nil }) else { return nil }
        playlist.tracks = previews
        return await playlist.warmArtworkCacheIfNeeded().map(PlaylistArtwork.data)
    }
}
