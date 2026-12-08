//
// SpotlightIndexer (iOS)
//
// CoreSpotlight integration: the library is findable from iOS system search
// (tracks, albums, artists; playlists are intentionally not indexed - their
// export names like "05 Spotify - Shazam" are noise in a system search).
//
// Sync model: three fingerprints live in files under Application Support
// (not UserDefaults, which is parsed whole at every launch) and double as the
// full-pass cursor. Every sync diffs the current database against them and
// touches only what changed:
//
//   - a track whose id is missing from the snapshot, or whose `date_modified`
//     changed (the scan rewrites it exactly when a file was added or updated),
//     is (re)indexed;
//   - a track that left the database (folder removal cascades, merges) is
//     deleted from the index - the database is the canon (ADR-0001), so a
//     file disappearing from disk alone never removes an index entry;
//   - albums and artists carry a cheap fingerprint (title + track count +
//     thumbnail size), so merges and artwork changes refresh them without a
//     per-item diff.
//
// The first sync after a fresh install finds an empty snapshot and indexes
// everything, chunked, saving the snapshot after each chunk: an interrupted
// pass resumes from where it stopped on the next launch. The sync is always
// scheduled after reconciliation ends (`.utility`, never before), so a cold
// start is not slowed down by indexing.
//
// A database reset (`LibraryManager.resetAllData()`) is not just another
// change to diff: it erases the file and re-migrates, so ids restart from 1
// and the snapshot's old entries would misdescribe whatever reuses them.
// `.libraryDataDidReset` routes that case to `resetIndex`, which wipes the
// system index and the snapshot outright before resyncing - see there.
//

import CoreSpotlight
import Foundation
import GRDB
import PetrichorCore
import UniformTypeIdentifiers

/// Identifier prefixes, also the `domainIdentifier` of the indexed items.
enum SpotlightDomain {
    static let track = "track"
    static let album = "album"
    static let artist = "artist"

    static func identifier(domain: String, value: String) -> String {
        "\(domain):\(value)"
    }
}

final actor SpotlightIndexer {
    static let shared = SpotlightIndexer()

    // MARK: - Snapshot Storage (also the full-pass cursor)

    enum Keys {
        /// [String: String] - "trackId" -> `String(date_modified)` at index time.
        static let trackSnapshot = "spotlight.indexedTracks"
        /// [String: String] - "albumId" -> "title|trackCount|thumbnailBytes".
        static let albumSnapshot = "spotlight.indexedAlbums"
        /// [String: String] - "artistName" -> "trackCount|thumbnailBytes".
        static let artistSnapshot = "spotlight.indexedArtists"
    }

    private let snapshotDirectory = URL.applicationSupportDirectory.appending(path: "Spotlight", directoryHint: .isDirectory)
    /// One pass at a time. A trigger that lands mid-pass - a library change,
    /// the end of a scan, a database reset - asks for one more pass instead of
    /// being dropped: the running pass may have read the database before the
    /// change (I-6.2, I-6.3, D-4).
    private var gate = RerunGate()
    /// Bumped by `resetIndex` before it wipes the index and snapshots. A pass
    /// captures this at its start and aborts before any write once it changes,
    /// so a mid-flight pass cannot write its pre-reset snapshot back over the
    /// wipe (and a reused id with a coinciding fingerprint cannot survive).
    var resetGeneration = 0

    /// Batch size for the full pass. Keeps one `indexSearchableItems` call (and
    /// one thumbnail batch) bounded, and gives the progress cursor a save
    /// point every `chunkSize` items.
    let chunkSize = 200

    let index = CSSearchableIndex.default()

    init() {
        // Earlier builds kept the snapshots in UserDefaults.
        for key in [Keys.trackSnapshot, Keys.albumSnapshot, Keys.artistSnapshot] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func snapshotURL(_ key: String) -> URL {
        snapshotDirectory.appending(path: "\(key).plist")
    }

    func loadSnapshot(_ key: String) -> [String: String] {
        guard let data = try? Data(contentsOf: snapshotURL(key)) else { return [:] }
        return (try? PropertyListDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func saveSnapshot(_ snapshot: [String: String], _ key: String) {
        do {
            try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
            try PropertyListEncoder().encode(snapshot).write(to: snapshotURL(key), options: .atomic)
        } catch {
            Logger.error("Spotlight: failed to save the \(key) snapshot: \(error)")
        }
    }

    /// Entry point, called from `LibraryManager`'s iOS reconciliation and
    /// rescan paths after the database is up to date, and from
    /// `observeLibraryChanges()` below. Fire-and-forget: runs at `.utility`
    /// priority and never blocks the caller.
    nonisolated static func scheduleSync(with databaseManager: DatabaseManager) {
        Task(priority: .utility) {
            await SpotlightIndexer.shared.syncAfterReconciliation(databaseManager: databaseManager)
        }
    }

    // MARK: - Change Notifications

    /// Guards the one-time observer registration below. Actor state, so
    /// `observeLibraryChanges()` needs no unsafe static bookkeeping.
    private var isObservingLibraryChanges = false

    /// Real database deletions - folder removal (`DMFolders.removeFolder`
    /// cascades to its tracks) and entity merges (`DMMerge.mergeAlbums` /
    /// `mergeArtists`) - happen in `Managers/`, which cannot import
    /// CoreSpotlight without breaking the platform-neutral seam rule. Every
    /// one of those call sites already ends by posting `.libraryDataDidChange`
    /// (folder removal through `loadMusicLibrary()` -> `refreshEntities()`,
    /// merges directly), so this listens for that instead: a resync re-diffs
    /// the live database against the snapshot, and the only entries it ever
    /// removes are ones no longer present there (ADR-0001 - a file merely
    /// missing from disk never triggers this notification on its own).
    ///
    /// Called once from `PetrichorApp`'s launch task, after Home is prepared. Idempotent.
    nonisolated static func observeLibraryChanges() {
        Task {
            await SpotlightIndexer.shared.registerLibraryChangeObservers()
        }
    }

    /// Registers the `.libraryDataDidChange` / `.libraryDataDidReset`
    /// observers exactly once. The observer blocks are `@Sendable`, so the
    /// main-actor `AppCoordinator.shared` lookup happens inside a
    /// `Task { @MainActor }` hop; the extracted `databaseManager` is
    /// nonisolated and crosses into the fire-and-forget sync as a value.
    private func registerLibraryChangeObservers() {
        guard !isObservingLibraryChanges else { return }
        isObservingLibraryChanges = true
        NotificationCenter.default.addObserver(
            forName: .libraryDataDidChange,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                guard let databaseManager = AppCoordinator.shared?.libraryManager.databaseManager else { return }
                Self.scheduleSync(with: databaseManager)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .libraryDataDidReset,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                guard let databaseManager = AppCoordinator.shared?.libraryManager.databaseManager else { return }
                Self.scheduleReset(with: databaseManager)
            }
        }
    }

    /// `resetDatabase()` erases the file and re-migrates: the next scan's
    /// tracks and albums start from id 1 again. A plain resync would diff
    /// those against the surviving snapshot and could read a reused id as
    /// "unchanged" if its digest happens to coincide with what the deleted
    /// row left behind - stale title/artist/album would then sit in the
    /// system index under content that no longer matches it. Wipe first
    /// (`resetIndex`), so the reused id has no prior digest to be confused
    /// with; run/`scheduleSync` after that resyncs as usual.
    nonisolated static func scheduleReset(with databaseManager: DatabaseManager) {
        Task(priority: .utility) {
            await SpotlightIndexer.shared.resetIndex(databaseManager: databaseManager)
        }
    }

    func syncAfterReconciliation(databaseManager: DatabaseManager) async {
        guard gate.request() else {
            Logger.info("Spotlight sync in progress, another pass will follow it")
            return
        }
        repeat {
            do {
                try await performSync(databaseManager: databaseManager)
            } catch {
                Logger.error("Spotlight sync failed: \(error)")
            }
        } while gate.finishPass()
    }

    /// Clears the system index and the three id/digest snapshots outright,
    /// then runs a normal sync: with an empty snapshot every current row
    /// reads as new and gets freshly indexed, so nothing from before the
    /// reset can survive under a reused id. The wipe is not gated - a reset
    /// must win even if a sync happens to be mid-flight, since the database
    /// underneath it was just erased regardless.
    func resetIndex(databaseManager: DatabaseManager) async {
        // Bump the generation before touching anything: a pass mid-flight
        // checks this before every write and aborts once it changes, so its
        // pre-reset snapshot cannot be written back over the wipe below.
        resetGeneration += 1

        do {
            try await index.deleteAllSearchableItems()
        } catch {
            Logger.error("Spotlight: failed to clear the index on reset: \(error)")
        }
        for key in [Keys.trackSnapshot, Keys.albumSnapshot, Keys.artistSnapshot] {
            try? FileManager.default.removeItem(at: snapshotURL(key))
        }
        Logger.info("Spotlight: cleared the index and snapshot after a database reset")

        // A sync already in flight holds pre-reset reads and stops writing
        // once it sees the new generation; the gate then runs one more pass
        // against the post-reset database.
        await syncAfterReconciliation(databaseManager: databaseManager)
    }
}
