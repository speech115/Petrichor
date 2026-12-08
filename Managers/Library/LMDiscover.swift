import Foundation

/// What one Discover load reads: the saved selection while any of it is
/// still active, else a fresh draw that avoids the previous one.
struct DiscoverDraw: Sendable {
    let savedIDs: [Int64]?
    let previousIDs: [Int64]
    let lastUpdated: Date?
    let count: Int
    let populateArtwork: Bool
    let now: Date

    /// Runs off the main actor; a fresh draw is recorded as shown.
    func read(from database: DatabaseManager) -> (tracks: [Track], drewFresh: Bool) {
        var (rows, drewFresh) = fetchRows(from: database)
        if drewFresh {
            database.recordDiscoverShown(trackIds: rows.compactMap(\.trackId), at: now)
        }
        if !populateArtwork {
            database.populateAlbumArtworkThumbnailsForTracks(&rows, limit: 4)
        }
        return (rows, drewFresh)
    }

    private func fetchRows(from database: DatabaseManager) -> (tracks: [Track], drewFresh: Bool) {
        if let savedIDs {
            let active = database.getActiveDiscoverTracks(
                byIds: savedIDs,
                drawnAt: lastUpdated,
                populateArtwork: populateArtwork
            )
            if !active.isEmpty {
                return (active, false)
            }
        }
        let fresh = database.getDiscoverTracks(
            limit: count,
            excluding: previousIDs,
            populateArtwork: populateArtwork,
            now: now
        )
        return (fresh, true)
    }
}

extension LibraryManager {
    // MARK: - Constants
    private static let discoverTrackIdsKey = "discoverTrackIds"
    private static let discoverLastUpdatedKey = "discoverLastUpdated"
    private static let discoverUpdateIntervalKey = "discoverUpdateInterval"
    private static let discoverTrackCountKey = "discoverTrackCount"

    private var discoverUpdateInterval: DiscoverUpdateInterval {
        let rawValue = userDefaults.string(forKey: Self.discoverUpdateIntervalKey) ?? DiscoverUpdateInterval.daily.rawValue
        return DiscoverUpdateInterval(rawValue: rawValue) ?? .daily
    }

    private var discoverTrackCount: Int {
        let count = userDefaults.integer(forKey: Self.discoverTrackCountKey)
        return count > 0 ? count : 50
    }

    var discoverLastUpdated: Date? {
        userDefaults.object(forKey: Self.discoverLastUpdatedKey) as? Date
    }

    // MARK: - Methods

    func loadDiscoverTracks(populateArtwork: Bool = true) async {
        if let pending = discoverLoadTask {
            await pending.value
            return
        }
        let draw = makeDiscoverDraw(populateArtwork: populateArtwork)
        let database = databaseManager

        let task = Task { @MainActor in
            let (tracks, drewFresh) = await Task.detached(priority: .userInitiated) {
                draw.read(from: database)
            }.value
            guard !Task.isCancelled else { return }
            applyLoadedDiscoverTracks(tracks, drewFresh: drewFresh, at: draw.now)
        }
        discoverLoadTask = task
        await task.value
    }

    private func makeDiscoverDraw(populateArtwork: Bool) -> DiscoverDraw {
        let storedIDs = userDefaults.array(forKey: Self.discoverTrackIdsKey) as? [Int64]
        return DiscoverDraw(
            savedIDs: shouldRefreshDiscover() || storedIDs?.isEmpty != false ? nil : storedIDs,
            previousIDs: storedIDs ?? [],
            lastUpdated: discoverLastUpdated,
            count: discoverTrackCount,
            populateArtwork: populateArtwork,
            now: Date()
        )
    }

    private func applyLoadedDiscoverTracks(_ tracks: [Track], drewFresh: Bool, at now: Date) {
        if drewFresh, !tracks.isEmpty {
            userDefaults.set(tracks.compactMap(\.trackId), forKey: Self.discoverTrackIdsKey)
            userDefaults.set(now, forKey: Self.discoverLastUpdatedKey)
            let relativePaths = tracks.map { LibraryPathStore.storedPath(for: $0.url) }
            AppCoordinator.shared?.playbackJournal.discoverShown(relativePaths: relativePaths, at: now)
        }
        discoverTracks = tracks
        discoverLoadTask = nil
        Logger.info("Discover tracks loaded (\(tracks.count), fresh=\(drewFresh))")
    }

    /// Keep the previous selection visible while the replacement is read.
    func refreshDiscoverTracks(populateArtwork: Bool = true) async {
        discoverLoadTask?.cancel()
        discoverLoadTask = nil
        userDefaults.removeObject(forKey: Self.discoverLastUpdatedKey)
        await loadDiscoverTracks(populateArtwork: populateArtwork)
    }

    /// Keeps a started track (including skips) out of later draws on both Mac and iPhone.
    func markHeardForDiscover(_ track: Track) {
        guard let trackId = track.trackId, discoverHeardSessionIds.insert(trackId).inserted else { return }
        let now = Date()
        let database = databaseManager
        let relativePath = LibraryPathStore.storedPath(for: track.url)
        AppCoordinator.shared?.playbackJournal.discoverHeard(relativePath: relativePath, at: now)
        Task.detached(priority: .utility) {
            database.recordDiscoverHeard(trackId: trackId, at: now)
        }
    }

    /// Check if discover list needs refresh
    private func shouldRefreshDiscover() -> Bool {
        guard let lastUpdated = userDefaults.object(forKey: Self.discoverLastUpdatedKey) as? Date else {
            return true
        }
        let timeElapsed = Date().timeIntervalSince(lastUpdated)
        return timeElapsed >= discoverUpdateInterval.timeInterval
    }
}
