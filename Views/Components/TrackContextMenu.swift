import SwiftUI

@MainActor
enum TrackContextMenu {
    /// A song row's menu in the Music app's order, one group per separator:
    /// Play, Add to Playlist, Play Next, Show Info, Show Album / Artist in
    /// Library, the favorite toggle. Add to Queue and Reveal in Finder are ours.
    static func createMenuItems(
        for track: Track,
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = [
            .button(title: String(localized: "Play"), icon: "play") {
                switch currentContext {
                case .library:
                    playlistManager.playTrack(track, fromTracks: [track])
                case .playlist(let playlist):
                    if let index = playlist.tracks.firstIndex(of: track) {
                        playlistManager.playTrackFromPlaylist(playlist, at: index)
                    }
                }
            },
            .divider,
            playlistMenu(adding: [track], playlistManager: playlistManager),
            .divider
        ]
        items += queueItems(for: [track], playlistManager: playlistManager)
        items += [.divider] + trackItems(for: track, playlistManager: playlistManager)
        if case .playlist(let playlist) = currentContext, playlist.type == .regular {
            items.append(.divider)
            items.append(.button(title: String(localized: "Remove from Playlist"), role: .destructive) {
                playlistManager.removeTrackFromPlaylist(track: track, playlistID: playlist.id)
            })
        }
        return items
    }

    static func createMenuItems(
        for tracks: [Track],
        playlistManager: PlaylistManager,
        currentContext: MenuContext
    ) -> [ContextMenuItem] {
        if tracks.count == 1, let track = tracks.first {
            return createMenuItems(
                for: track,
                playlistManager: playlistManager,
                currentContext: currentContext
            )
        }

        let allFavorited = tracks.allSatisfy { $0.isFavorite }
        var items = playbackAndPlaylistPrefix(for: tracks, playlistManager: playlistManager)
        items += queueItems(for: tracks, playlistManager: playlistManager)
        items += [
            .divider,
            .button(title: allFavorited ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites")) {
                playlistManager.toggleFavorite(for: tracks, setTo: !allFavorited)
            }
        ]
        if case .playlist(let playlist) = currentContext, playlist.type == .regular {
            items.append(.divider)
            items.append(.button(title: String(localized: "Remove from Playlist"), role: .destructive) {
                Task { await playlistManager.removeTracksFromPlaylist(tracks: tracks, playlistID: playlist.id) }
            })
        }
        return items
    }

    private static func playbackAndPlaylistPrefix(
        for tracks: [Track],
        playlistManager: PlaylistManager
    ) -> [ContextMenuItem] {
        [
            .button(title: String(localized: "Play"), icon: "play") {
                if let firstTrack = tracks.first {
                    playlistManager.playTrack(firstTrack, fromTracks: tracks)
                }
            },
            .divider,
            playlistMenu(adding: tracks, playlistManager: playlistManager),
            .divider
        ]
    }

    /// The player's "…" menu: the song's own groups, without playback.
    static func createPlayerViewMenuItems(
        for track: Track,
        playlistManager: PlaylistManager
    ) -> [ContextMenuItem] {
        [playlistMenu(adding: [track], playlistManager: playlistManager), .divider]
            + trackItems(for: track, playlistManager: playlistManager)
    }

    // MARK: - Groups

    private static func queueItems(for tracks: [Track], playlistManager: PlaylistManager) -> [ContextMenuItem] {
        [
            .button(title: String(localized: "Play Next"), icon: "text.line.first.and.arrowtriangle.forward") {
                for track in tracks.reversed() {
                    playlistManager.playNext(track)
                }
            },
            .button(title: String(localized: "Add to Queue")) {
                for track in tracks {
                    playlistManager.addToQueue(track)
                }
            }
        ]
    }

    /// Show Info, Show Album / Artist in Library, the favorite toggle, Reveal in Finder.
    private static func trackItems(for track: Track, playlistManager: PlaylistManager) -> [ContextMenuItem] {
        [
            .button(title: String(localized: "Show Info")) {
                NotificationCenter.default.post(
                    name: NSNotification.Name("ShowTrackInfo"),
                    object: nil,
                    userInfo: ["track": track]
                )
            },
            .divider,
            .button(title: String(localized: "Show Album in Library")) { goToAlbum(of: track) },
            .button(title: String(localized: "Show Artist in Library")) { goToArtist(of: track) },
            .divider,
            .button(title: track.isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites")) {
                playlistManager.toggleFavorite(for: track)
            },
            .divider,
            revealInFinderItem(for: track)
        ]
    }

    private static func revealInFinderItem(for track: Track) -> ContextMenuItem {
        #if os(macOS)
        return .button(title: String(localized: "Reveal in Finder")) {
            NSWorkspace.shared.selectFile(track.url.path, inFileViewerRootedAtPath: "")
        }
        #else
        return .button(title: String(localized: "Copy File Path")) {
            UIPasteboard.general.string = track.url.path
        }
        #endif
    }

    /// Add to Playlist: New Playlist…, then every regular playlist, as plain
    /// names. Adding a song a playlist already holds changes nothing.
    private static func playlistMenu(adding tracks: [Track], playlistManager: PlaylistManager) -> ContextMenuItem {
        var items: [ContextMenuItem] = [
            .button(title: String(localized: "New Playlist...")) {
                playlistManager.showCreatePlaylistModal(with: tracks)
            }
        ]
        let playlists = playlistManager.playlists.filter { $0.type == .regular }
        if !playlists.isEmpty {
            items.append(.divider)
            for playlist in playlists {
                items.append(.button(title: PlaylistDisplay.name(for: playlist)) {
                    Task {
                        await playlistManager.addTracksToPlaylist(tracks: tracks, playlistID: playlist.id)
                    }
                })
            }
        }
        return .menu(title: String(localized: "Add to Playlist"), items: items)
    }

    /// Opens the track's album page; titles aren't unique, so the album id goes along.
    static func goToAlbum(of track: Track) {
        postGoToNotification(filterType: .albums, filterValue: track.album, albumId: track.albumId)
    }

    // ponytail: a multi-artist credit links only its first name; split the
    // text into one link per artist if the others are missed.
    /// Opens the page of the track's first credited artist.
    static func goToArtist(of track: Track) {
        let filterType = LibraryFilterType.artists
        let artists = ArtistParser.parse(
            filterType.getValue(from: track),
            unknownPlaceholder: filterType.unknownPlaceholder,
            role: filterType.artistRole
        )
        guard let first = artists.first else { return }
        postGoToNotification(filterType: filterType, filterValue: first)
    }

    private static func postGoToNotification(filterType: LibraryFilterType, filterValue: String, albumId: Int64? = nil) {
        var userInfo: [AnyHashable: Any] = [
            "filterType": filterType,
            "filterValue": filterValue
        ]
        userInfo["albumId"] = albumId
        NotificationCenter.default.post(name: .goToLibraryFilter, object: nil, userInfo: userInfo)
    }

    enum MenuContext {
        case library
        case playlist(Playlist)
    }
}

struct ContextMenuItemView: View {
    let item: ContextMenuItem
    
    var body: some View {
        switch item {
        case .button(_, _, _, let action):
            Button(action: action) {
                HStack {
                    if let icon = item.icon {
                        Image(systemName: icon)
                            .frame(width: 16)
                    }
                    Text(item.title)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            
        case .menu(_, _, let items):
            Menu {
                ForEach(items, id: \.id) { subItem in
                    ContextMenuItemView(item: subItem)
                }
            } label: {
                HStack {
                    if let icon = item.icon {
                        Image(systemName: icon)
                            .frame(width: 16)
                    }
                    Text(item.title)
                    Spacer()
                }
            }
            
        case .divider:
            Divider()
        }
    }
}
