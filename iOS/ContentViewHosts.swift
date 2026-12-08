//
// ContentViewHosts (iOS)
//
// Background observation hosts and import summary formatting extracted from
// ContentView so ContentView stays below SwiftLint's file-length limit.
//

import SwiftUI

/// Warms list snapshots and playlist covers in the background. A separate
/// view so the catalog and cache publishers redraw only this, not the tab
/// hierarchy: every played track republishes the smart playlists, and
/// redrawing the root that often swallowed the mini-player tap.
struct LibraryPreparation: View {
    @EnvironmentObject var libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    @ObservedObject var playlistMetadata: PlaylistMetadataObservation
    @ObservedObject private var screenCache = LibraryScreenCache.shared

    var body: some View {
        Color.clear
            .onReceive(NotificationCenter.default.publisher(for: .trackFavoriteStatusChanged)) { _ in
                screenCache.invalidateTrackLists()
            }
            .onReceive(NotificationCenter.default.publisher(for: .trackPlaybackHistoryChanged)) { _ in
                screenCache.invalidateHomeFeed()
            }
            .task(id: "\(libraryManager.libraryRevision)-\(libraryManager.entitiesLoaded)-"
                + "\(libraryManager.launchWorkStarted)-\(screenCache.trackRevision)") {
                // Warming whole-library lists waits for launch preparation to finish.
                guard libraryManager.entitiesLoaded, libraryManager.launchWorkStarted else { return }
                await screenCache.prepareDiscover(libraryManager)
                if let favorites = playlistManager.playlists.first(where: { $0.name == DefaultPlaylists.favorites }) {
                    await LibraryScreenCache.shared.preparePlaylist(favorites, library: libraryManager, manager: playlistManager)
                }
                await screenCache.warmTopPlaylists(
                    playlistMetadata.playlists,
                    library: libraryManager,
                    manager: playlistManager
                )
                await LibraryScreenCache.shared.prepareLibrary(libraryManager)
            }
            .task(id: LibraryScreenCache.playlistPreviewIdentity(
                playlistMetadata.playlists,
                revision: libraryManager.libraryRevision,
                trackRevision: screenCache.trackRevision
            )) {
                await screenCache.preparePlaylistPreviews(playlistMetadata.playlists, library: libraryManager)
            }
    }
}

/// Hosts the rare merge sheet so observing `LibraryManager` stays outside
/// `ContentView` and never rebuilds the four tabs on scan/entity publications.
struct MergeSheetHost: View {
    @ObservedObject var libraryManager: LibraryManager

    var body: some View {
        Color.clear
            .sheet(item: $libraryManager.pendingMergeRequest) { request in
                NavigationStack {
                    MergeEntitySheet(request: request)
                        .environmentObject(libraryManager)
                }
            }
    }
}

extension ContentView {
    /// One-line digest of a playlist import, mirroring the macOS notification.
    static func importSummary(for result: BulkImportResult) -> String {
        var parts: [String] = []

        if result.successful > 0 {
            parts.append(String(
                localized: "Successfully imported \(result.successful) playlists (\(result.totalTracksImported) tracks)"
            ))
        }

        if result.withWarnings > 0 {
            parts.append(String(
                localized: "Imported \(result.withWarnings) playlists with \(result.totalTracksMissing) missing tracks"
            ))
        }

        if result.failed > 0 {
            parts.append(String(localized: "Failed to import \(result.failed) playlists"))
        }

        return parts.joined(separator: "\n")
    }
}
