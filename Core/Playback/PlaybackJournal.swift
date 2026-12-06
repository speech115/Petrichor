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
            path
        }
    }

    var timestamp: Date {
        switch self {
        case .played(_, let at),
             .favorite(_, _, let at),
             .discoverHeard(_, let at),
             .discoverShown(_, let at):
            at
        }
    }
}

enum PlaybackJournalCodec {
    private struct LineDTO: Codable {
        var ts: String
        var type: String
        var path: String
        var value: Bool?

        enum CodingKeys: String, CodingKey {
            case ts, type, path, value
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(ts, forKey: .ts)
            try container.encode(type, forKey: .type)
            try container.encode(path, forKey: .path)
            try container.encodeIfPresent(value, forKey: .value)
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder = JSONDecoder()

    /// Milliseconds, so two events in one second keep their order against the
    /// applied-through cursor (I-7.3, D-8). Whole-second lines written before
    /// still decode.
    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondStyle = Date.ISO8601FormatStyle()

    private static func decodeTimestamp(_ text: String) -> Date? {
        (try? timestampStyle.parse(text)) ?? (try? wholeSecondStyle.parse(text))
    }

    static func encodeLine(_ event: PlaybackJournalEvent) throws -> String {
        let dto: LineDTO
        switch event {
        case .played(let path, let at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "played", path: path, value: nil)
        case .favorite(let path, let value, let at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "favorite", path: path, value: value)
        case .discoverHeard(let path, let at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "discover_heard", path: path, value: nil)
        case .discoverShown(let path, let at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "discover_shown", path: path, value: nil)
        }
        let data = try encoder.encode(dto)
        guard let line = String(data: data, encoding: .utf8) else {
            throw CodecError.utf8
        }
        return line
    }

    static func decodeLine(_ line: String) throws -> PlaybackJournalEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CodecError.emptyLine }
        guard let data = trimmed.data(using: .utf8) else { throw CodecError.utf8 }

        let dto: LineDTO
        do {
            dto = try decoder.decode(LineDTO.self, from: data)
        } catch {
            throw CodecError.malformed(trimmed)
        }

        guard let timestamp = decodeTimestamp(dto.ts),
              !dto.path.isEmpty
        else {
            throw CodecError.malformed(trimmed)
        }

        switch dto.type {
        case "played":
            return .played(path: dto.path, at: timestamp)
        case "favorite":
            guard let value = dto.value else { throw CodecError.malformed(trimmed) }
            return .favorite(path: dto.path, value: value, at: timestamp)
        case "discover_heard":
            return .discoverHeard(path: dto.path, at: timestamp)
        case "discover_shown":
            return .discoverShown(path: dto.path, at: timestamp)
        default:
            throw CodecError.malformed(trimmed)
        }
    }

    /// Every newline-terminated line must decode. A last line without its
    /// newline may be torn (the writer was killed mid-append, or the sync job
    /// copied the file while it grew): it is returned when it decodes and
    /// otherwise left for the next read, so one torn line never stops the
    /// whole journal.
    static func decodeLines(_ text: String) throws -> [PlaybackJournalEvent] {
        var lines = text
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        let tail = text.last?.isNewline == false ? lines.popLast() : nil
        var events = try lines
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(decodeLine)
        if let tail, let event = try? decodeLine(tail) {
            events.append(event)
        }
        return events
    }

    enum CodecError: Error, Equatable {
        case utf8
        case emptyLine
        case malformed(String)
    }
}

/// Mutable track projection used by the pure apply pass (and mirrored into the
/// database by `PlaybackJournalApplier`).
struct PlaybackJournalTrackState: Equatable, Sendable {
    /// The path as stored on this device: absolute on macOS, relative to
    /// `Documents` on iOS.
    var path: String
    var playCount: Int
    var isFavorite: Bool
    var dateFavorited: Date?
    var lastPlayedDate: Date?
    /// When this device last set or cleared the favorite, from its own journal.
    var localFavoriteChange: Date?
    var discoverHeardAt: Date?
    var discoverLastShownAt: Date?
}

struct PlaybackJournalApplyResult: Equatable, Sendable {
    var applied: Int
    var skipped: Int
    var cursor: Date?
}

enum PlaybackJournalApply {
    /// Paths are written as each device stores them: the Mac's absolute
    /// `/Users/…/Моя музыка/a.mp3` and the phone's `Моя музыка/a.mp3`. They
    /// match when equal or when either ends with `"/"` plus the other. Swift
    /// compares canonically, so the phone's NFD names equal the Mac's NFC.
    static func matches(storedPath: String, eventPath: String) -> Bool {
        storedPath == eventPath
            || storedPath.hasSuffix("/" + eventPath)
            || eventPath.hasSuffix("/" + storedPath)
    }

    /// Applies events whose timestamp is strictly after `cursor`. Zero or
    /// more than one path match increments `skipped`. The returned cursor is
    /// the timestamp of the last successfully applied event (or the input
    /// cursor when nothing applied).
    static func apply(
        events: [PlaybackJournalEvent],
        to tracks: inout [PlaybackJournalTrackState],
        cursor: Date?
    ) -> PlaybackJournalApplyResult {
        let pending = events
            .filter { event in
                guard let cursor else { return true }
                return event.timestamp > cursor
            }
            .sorted { $0.timestamp < $1.timestamp }

        var applied = 0
        var skipped = 0
        var newCursor = cursor

        for event in pending {
            let indices = tracks.indices.filter {
                matches(storedPath: tracks[$0].path, eventPath: event.path)
            }
            guard indices.count == 1, let index = indices.first else {
                skipped += 1
                continue
            }

            switch event {
            case .played(_, let at):
                tracks[index].playCount += 1
                if let existing = tracks[index].lastPlayedDate {
                    tracks[index].lastPlayedDate = max(existing, at)
                } else {
                    tracks[index].lastPlayedDate = at
                }
            case .favorite(_, let value, let at):
                // A later toggle on this device wins; its own event settles the
                // peer. The superseded event still advances the cursor.
                if let local = tracks[index].localFavoriteChange, local > at { break }
                tracks[index].isFavorite = value
                tracks[index].dateFavorited = value ? at : nil
            case .discoverHeard(_, let at):
                if let existing = tracks[index].discoverHeardAt {
                    tracks[index].discoverHeardAt = max(existing, at)
                } else {
                    tracks[index].discoverHeardAt = at
                }
            case .discoverShown(_, let at):
                if let existing = tracks[index].discoverLastShownAt {
                    tracks[index].discoverLastShownAt = max(existing, at)
                } else {
                    tracks[index].discoverLastShownAt = at
                }
            }

            applied += 1
            newCursor = event.timestamp
        }

        return PlaybackJournalApplyResult(applied: applied, skipped: skipped, cursor: newCursor)
    }
}
