//
//  PlaybackJournalCodec.swift
//  Petrichor
//
//  JSONL serialization and pure apply pass for PlaybackJournal.
//

import Foundation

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

    enum CodecError: Error, Equatable {
        case utf8
        case emptyLine
        case malformed(String)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder = JSONDecoder()
    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondStyle = Date.ISO8601FormatStyle()

    private static func decodeTimestamp(_ text: String) -> Date? {
        (try? timestampStyle.parse(text)) ?? (try? wholeSecondStyle.parse(text))
    }

    static func encodeLine(_ event: PlaybackJournalEvent) throws -> String {
        let dto: LineDTO
        switch event {
        case let .played(path, at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "played", path: path, value: nil)
        case let .favorite(path, value, at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "favorite", path: path, value: value)
        case let .discoverHeard(path, at):
            dto = LineDTO(ts: at.formatted(timestampStyle), type: "discover_heard", path: path, value: nil)
        case let .discoverShown(path, at):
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

        guard let timestamp = decodeTimestamp(dto.ts), !dto.path.isEmpty else {
            throw CodecError.malformed(trimmed)
        }
        return try buildEvent(from: dto, timestamp: timestamp, rawLine: trimmed)
    }

    private static func buildEvent(from dto: LineDTO, timestamp: Date, rawLine: String) throws -> PlaybackJournalEvent {
        switch dto.type {
        case "played":
            return .played(path: dto.path, at: timestamp)
        case "favorite":
            guard let value = dto.value else { throw CodecError.malformed(rawLine) }
            return .favorite(path: dto.path, value: value, at: timestamp)
        case "discover_heard":
            return .discoverHeard(path: dto.path, at: timestamp)
        case "discover_shown":
            return .discoverShown(path: dto.path, at: timestamp)
        default:
            throw CodecError.malformed(rawLine)
        }
    }

    /// Every newline-terminated line must decode. A last line without its
    /// newline may be torn and is deferred until complete.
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
}

enum PlaybackJournalApply {
    static func matches(storedPath: String, eventPath: String) -> Bool {
        storedPath == eventPath
            || storedPath.hasSuffix("/" + eventPath)
            || eventPath.hasSuffix("/" + storedPath)
    }

    static func apply(
        events: [PlaybackJournalEvent],
        to tracks: inout [PlaybackJournalTrackState],
        cursor: Date?
    ) -> PlaybackJournalApplyResult {
        let pending = events
            .filter { event in cursor.map { event.timestamp > $0 } ?? true }
            .sorted { $0.timestamp < $1.timestamp }

        var applied = 0
        var skipped = 0
        var newCursor = cursor

        for event in pending {
            let indices = tracks.indices.filter { matches(storedPath: tracks[$0].path, eventPath: event.path) }
            guard indices.count == 1, let index = indices.first else {
                skipped += 1
                continue
            }

            applyEvent(event, to: &tracks[index])
            applied += 1
            newCursor = event.timestamp
        }

        return PlaybackJournalApplyResult(applied: applied, skipped: skipped, cursor: newCursor)
    }

    private static func applyEvent(_ event: PlaybackJournalEvent, to track: inout PlaybackJournalTrackState) {
        switch event {
        case .played(_, let at):
            track.playCount += 1
            track.lastPlayedDate = track.lastPlayedDate.map { max($0, at) } ?? at
        case let .favorite(_, value, at):
            // A later toggle on this device wins; superseded event still advances the cursor.
            if let local = track.localFavoriteChange, local > at { return }
            track.isFavorite = value
            track.dateFavorited = value ? at : nil
        case .discoverHeard(_, let at):
            track.discoverHeardAt = track.discoverHeardAt.map { max($0, at) } ?? at
        case .discoverShown(_, let at):
            track.discoverLastShownAt = track.discoverLastShownAt.map { max($0, at) } ?? at
        }
    }
}
