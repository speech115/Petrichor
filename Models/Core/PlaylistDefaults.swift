//
//  PlaylistDefaults.swift
//  Petrichor
//
//  Collage artwork rendering, default smart playlist definitions, and value conformance for Playlist.
//

import Foundation
import ImageIO

extension Playlist {
    mutating func removeTrack(_ track: Track) {
        guard type == .regular && isContentEditable else { return }

        Logger.info("Attempting to remove track: \(track.title) with trackId: \(track.trackId ?? -1)")
        Logger.info("Current tracks count: \(tracks.count)")

        if let trackId = track.trackId {
            let beforeCount = tracks.count
            tracks.removeAll { $0.trackId == trackId }
            Logger.info("Removed \(beforeCount - tracks.count) tracks")
        } else {
            tracks.removeAll { $0.id == track.id }
        }

        dateModified = Date()
        PlaylistArtworkCache.shared.clearCache(for: id)
    }

    var totalDuration: Double {
        tracks.reduce(0) { $0 + $1.duration }
    }

    var formattedTotalDuration: String {
        HelperUtils.formattedDuration(totalDuration)
    }

    var artworkData: Data? {
        if let customCover = coverArtworkData {
            return customCover
        }
        let selected = collageTracks()
        let selectedIDs = selected.compactMap { $0.trackId }
        return PlaylistArtworkCache.shared.getCachedArtwork(for: id, currentTrackIDs: selectedIDs)
    }

    func warmArtworkCacheIfNeeded() async -> Data? {
        if let customCover = coverArtworkData {
            return customCover
        }
        let selected = collageTracks()
        let selectedIDs = selected.compactMap { $0.trackId }
        if let cached = PlaylistArtworkCache.shared.getCachedArtwork(for: id, currentTrackIDs: selectedIDs) {
            return cached
        }
        let playlistID = id
        let collage = await Task.detached(priority: .utility) {
            Self.renderCollageArtwork(from: selected)
        }.value
        if let collage {
            PlaylistArtworkCache.shared.setCachedArtwork(collage, for: playlistID, trackIDs: selectedIDs)
        }
        return collage
    }

    var artworkSignature: String {
        if coverArtworkData != nil {
            return "\(id)-custom"
        }
        var digest: Int64 = 0
        for track in tracks {
            if let trackId = track.trackId { digest = digest &+ trackId }
        }
        return "\(id)-\(tracks.count)-\(digest)"
    }

    var trackLimit: Int? {
        smartCriteria?.limit
    }

    private func collageTracks() -> [Track] {
        let candidates = tracks
            .filter { $0.artworkData != nil }
            .sorted { ($0.trackId ?? .max) < ($1.trackId ?? .max) }

        var seenAlbumIds = Set<Int64>()
        var result: [Track] = []
        for track in candidates {
            guard let albumId = track.albumId, !seenAlbumIds.contains(albumId) else { continue }
            seenAlbumIds.insert(albumId)
            result.append(track)
            if result.count == 4 { return result }
        }
        if result.count < 4 {
            for track in candidates where !result.contains(where: { $0.id == track.id }) {
                result.append(track)
                if result.count == 4 { break }
            }
        }
        return result
    }

    static func renderCollageArtwork(from collageTracks: [Track]) -> Data? {
        guard !collageTracks.isEmpty else { return nil }

        let pixelSize = 256
        let size = CGFloat(pixelSize)
        guard let context = makeCollageContext(pixelSize: pixelSize, size: size) else {
            Logger.warning("Failed to create CGContext for collage")
            return nil
        }

        drawCollageTiles(from: collageTracks, in: context, size: size)

        guard let collageImage = context.makeImage() else {
            Logger.warning("Failed to create CGImage from collage context")
            return nil
        }

        // Software HEVC encode deadlocks under concurrent invocation on Intel (issue #265),
        // so mirror the JPEG fallback used by ImageUtils.compressImage.
        return ImageUtils.encodeArtwork(collageImage)
    }

    private static func makeCollageContext(pixelSize: Int, size: CGFloat) -> CGContext? {
        guard let context = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return context
    }

    private static func drawCollageTiles(from collageTracks: [Track], in context: CGContext, size: CGFloat) {
        let count = collageTracks.count
        if count == 1 {
            if let cgImage = decodeCollageTile(from: collageTracks[0].artworkData) {
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            }
            return
        }

        let positions = [(0, 0), (1, 0), (0, 1), (1, 1)]
        for (index, (col, row)) in positions.enumerated() {
            let trackIndex = count == 2 ? (index == 0 || index == 3 ? 0 : 1) : index % count
            guard let cgImage = decodeCollageTile(from: collageTracks[trackIndex].artworkData) else { continue }
            context.draw(
                cgImage,
                in: CGRect(x: CGFloat(col) * size / 2, y: CGFloat(row) * size / 2, width: size / 2, height: size / 2)
            )
        }
    }

    private static func decodeCollageTile(from data: Data?) -> CGImage? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func createDefaultSmartPlaylists() -> [Playlist] {
        [
            defaultSmartPlaylist(
                name: DefaultPlaylists.favorites,
                rule: SmartPlaylistCriteria.Rule(field: "isFavorite", condition: .equals, value: "true"),
                limit: nil,
                sortBy: "dateFavorited"
            ),
            defaultSmartPlaylist(
                name: DefaultPlaylists.mostPlayed,
                rule: SmartPlaylistCriteria.Rule(field: "playCount", condition: .greaterThanOrEqual, value: "5"),
                limit: 25,
                sortBy: "playCount"
            ),
            defaultSmartPlaylist(
                name: DefaultPlaylists.recentlyPlayed,
                rule: SmartPlaylistCriteria.Rule(field: "lastPlayedDate", condition: .greaterThan, value: "7days"),
                limit: 25,
                sortBy: "lastPlayedDate"
            ),
        ]
    }

    private static func defaultSmartPlaylist(
        name: String,
        rule: SmartPlaylistCriteria.Rule,
        limit: Int?,
        sortBy: String
    ) -> Playlist {
        Playlist(
            name: name,
            criteria: SmartPlaylistCriteria(
                rules: [rule],
                limit: limit,
                sortBy: sortBy,
                sortAscending: false
            ),
            isUserEditable: false
        )
    }
}

extension Playlist: Equatable, Hashable {
    static func == (lhs: Playlist, rhs: Playlist) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
