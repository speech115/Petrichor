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

/// Where this device keeps its own journal (`outbox`) and the copy of the
/// other device's journal (`inbox`). iOS uses `Documents/Sync`, the folder
/// `devicectl` reaches; macOS uses `Application Support/<bundle id>/Sync`, so
/// a debug build never reads or writes the release app's files.
enum PlaybackJournalFiles {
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
