//
// PlaybackJournal
//
// Fifth platform seam: each device appends its listen/favorite events to its
// own JSONL file, and the other device applies them. The files travel between
// the Mac and the iPhone through the Mac-side `phone-sync.sh` LaunchAgent
// (see the petrichor-device skill); the apps only read and write `Sync/`.
//

import Foundation

/// Records listen, favorite, and Discover exposure mutations for the other device.
@MainActor
protocol PlaybackJournal: AnyObject {
    func trackPlayed(relativePath: String, at date: Date)
    func favoriteChanged(relativePath: String, value: Bool, at date: Date)
    func discoverHeard(relativePath: String, at date: Date)
    func discoverShown(relativePaths: [String], at date: Date)
    func flush() async
}

/// Resolved storage locations for this device's journal (`outbox`) and the
/// peer device's journal (`inbox`).
struct PlaybackJournalLocation: Equatable, Sendable {
    let directory: URL
    let outbox: URL
    let inbox: URL
    let isSharedFolder: Bool
}

/// Where this device keeps its own journal (`outbox`) and the copy of the
/// other device's journal (`inbox`).
///
/// By default each platform uses its local `Sync/` directory. When the user
/// picks a shared folder (such as an iCloud Drive folder) in Settings, both
/// platforms resolve that security-scoped bookmark and write to distinct files
/// (`mac-journal.jsonl` vs `ios-journal.jsonl`) so neither overwrites the other.
enum PlaybackJournalFiles {
    static let syncFolderBookmarkKey = "playbackJournalSyncFolderBookmark"

    static let directory: URL = {
        #if os(iOS)
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sync", isDirectory: true)
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? About.bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Sync", isDirectory: true)
        #endif
    }()

    static let outbox = directory.appendingPathComponent("playback-journal.jsonl")
    static let inbox = directory.appendingPathComponent("peer-journal.jsonl")

    static let sharedOutboxFilename: String = {
        #if os(iOS)
        "ios-journal.jsonl"
        #else
        "mac-journal.jsonl"
        #endif
    }()

    static let sharedInboxFilename: String = {
        #if os(iOS)
        "mac-journal.jsonl"
        #else
        "ios-journal.jsonl"
        #endif
    }()

    static var localLocation: PlaybackJournalLocation {
        PlaybackJournalLocation(
            directory: directory,
            outbox: outbox,
            inbox: inbox,
            isSharedFolder: false
        )
    }

    static func sharedLocation(in folder: URL) -> PlaybackJournalLocation {
        PlaybackJournalLocation(
            directory: folder,
            outbox: folder.appendingPathComponent(sharedOutboxFilename),
            inbox: folder.appendingPathComponent(sharedInboxFilename),
            isSharedFolder: true
        )
    }

    /// Saves a user-selected shared folder (e.g. an iCloud Drive directory) as
    /// a security-scoped bookmark, seeding it with the existing local outbox if
    /// this device has not written to the shared folder yet.
    static func saveSharedFolder(
        _ folderURL: URL,
        defaults: UserDefaults = .standard,
        seedFrom localOutbox: URL? = PlaybackJournalFiles.outbox
    ) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        let bookmark = try createBookmark(for: folderURL)
        defaults.set(bookmark, forKey: syncFolderBookmarkKey)
        seedSharedOutboxIfNeeded(in: folderURL, from: localOutbox)
    }

    static func clearSharedFolder(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: syncFolderBookmarkKey)
    }

    static func sharedFolderDisplayName(defaults: UserDefaults = .standard) -> String? {
        guard let resolved = resolveBookmark(defaults: defaults) else { return nil }
        return resolved.url.lastPathComponent
    }

    /// Runs `body` with the currently configured journal location. When a
    /// shared folder bookmark is active, security-scoped access is held for
    /// the duration of `body` and released on exit.
    static func withResolvedLocation<T>(
        defaults: UserDefaults = .standard,
        _ body: (PlaybackJournalLocation) throws -> T
    ) rethrows -> T {
        guard let resolved = resolveBookmark(defaults: defaults) else {
            return try body(localLocation)
        }
        let accessed = resolved.url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                resolved.url.stopAccessingSecurityScopedResource()
            }
        }
        if resolved.isStale, let refreshed = try? createBookmark(for: resolved.url) {
            defaults.set(refreshed, forKey: syncFolderBookmarkKey)
        }
        return try body(sharedLocation(in: resolved.url))
    }

    /// Async counterpart to `withResolvedLocation` so callers can await while
    /// holding security-scoped access to the shared folder.
    static func withResolvedLocationAsync<T>(
        defaults: UserDefaults = .standard,
        _ body: (PlaybackJournalLocation) async throws -> T
    ) async rethrows -> T {
        guard let resolved = resolveBookmark(defaults: defaults) else {
            return try await body(localLocation)
        }
        let accessed = resolved.url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                resolved.url.stopAccessingSecurityScopedResource()
            }
        }
        if resolved.isStale, let refreshed = try? createBookmark(for: resolved.url) {
            defaults.set(refreshed, forKey: syncFolderBookmarkKey)
        }
        return try await body(sharedLocation(in: resolved.url))
    }

    private static func createBookmark(for url: URL) throws -> Data {
        #if os(macOS)
        try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif
    }

    private static func resolveBookmark(defaults: UserDefaults) -> (url: URL, isStale: Bool)? {
        guard let data = defaults.data(forKey: syncFolderBookmarkKey) else { return nil }
        var isStale = false
        do {
            #if os(macOS)
            let url = try URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            let url = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
            return (url, isStale)
        } catch {
            Logger.warning("PlaybackJournal sync folder bookmark failed to resolve: \(error)")
            return nil
        }
    }

    private static func seedSharedOutboxIfNeeded(in folderURL: URL, from localOutbox: URL?) {
        guard let localOutbox else { return }
        let fileManager = FileManager.default
        let destination = folderURL.appendingPathComponent(sharedOutboxFilename)
        guard fileManager.fileExists(atPath: localOutbox.path),
              !fileManager.fileExists(atPath: destination.path) else {
            return
        }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { url in
            if !fileManager.fileExists(atPath: url.path) {
                try? fileManager.copyItem(at: localOutbox, to: url)
            }
        }
        if let coordinationError {
            Logger.warning("PlaybackJournal seed copy coordination failed: \(coordinationError)")
        }
    }
}

/// One JSONL line in a `PlaybackJournalFiles` journal.
enum PlaybackJournalEvent: Equatable, Sendable {
    case played(path: String, at: Date)
    case favorite(path: String, value: Bool, at: Date)
    case discoverHeard(path: String, at: Date)
    case discoverShown(path: String, at: Date)

    var path: String {
        switch self {
        case .played(let path, _),
             .favorite(let path, _, _),
             .discoverHeard(let path, _),
             .discoverShown(let path, _):
            return path
        }
    }

    var timestamp: Date {
        switch self {
        case .played(_, let at),
             .favorite(_, _, let at),
             .discoverHeard(_, let at),
             .discoverShown(_, let at):
            return at
        }
    }
}

/// Mutable track projection used by the pure apply pass (and mirrored into the
/// database by `PlaybackJournalApplier`).
struct PlaybackJournalTrackState: Equatable, Sendable {
    var path: String
    var playCount: Int
    var isFavorite: Bool
    var dateFavorited: Date?
    var lastPlayedDate: Date?
    var localFavoriteChange: Date?
    var discoverHeardAt: Date?
    var discoverLastShownAt: Date?
}

struct PlaybackJournalApplyResult: Equatable, Sendable {
    var applied: Int
    var skipped: Int
    var cursor: Date?
}
