import Foundation

public struct LyricLine: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public let text: String
    public let startTime: TimeInterval // seconds
    public var endTime: TimeInterval?  // seconds; nil for the last line

    public init(text: String, startTime: TimeInterval, endTime: TimeInterval? = nil) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
    }
}

public typealias Lyrics = [LyricLine]

public extension Collection where Element == LyricLine {
    var hasTimedLyrics: Bool {
        contains { $0.startTime > 0 || $0.endTime != nil }
    }
}

public extension LyricLine {
    /// Normalize CRLF / lone CR line endings to LF so block- and line-splitting
    /// behave consistently regardless of how the lyric file was authored.
    static func normalizingNewlines(_ string: String) -> String {
        string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// Parse the lyrics from the LRC files
    static func parseLRC(from lrcString: String) -> Lyrics {
        // Fraction after "." or ":" — `[mm:ss:xx]` is a common variant.
        let pattern = "\\[(\\d+):(\\d+)(?:[.:](\\d+))?\\]"
        // Enhanced-LRC inline word timing tags, e.g. <00:12.50>, are stripped from the displayed text
        let wordTagPattern = "<\\d+:\\d+(?:\\.\\d+)?>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let lyrics = normalizingNewlines(lrcString).components(separatedBy: "\n").flatMap { line in
            let text = line.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                .replacingOccurrences(of: wordTagPattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).map { match in
                LyricLine(text: text, startTime: lrcTime(match, in: line as NSString))
            }
        }
        // Stable sort: ties keep the authored line order.
        var sorted = lyrics.enumerated()
            .sorted { ($0.element.startTime, $0.offset) < ($1.element.startTime, $1.offset) }
            .map(\.element)
        // Each line ends at the next DISTINCT timestamp: lines sharing one inherit the group's window.
        for index in sorted.indices.dropLast().reversed() {
            sorted[index].endTime = sorted[index].startTime == sorted[index + 1].startTime
                ? sorted[index + 1].endTime
                : sorted[index + 1].startTime
        }
        return sorted
    }

    /// `[mm:ss.xx]` in seconds; the fraction's precision is its digit count.
    private static func lrcTime(_ match: NSTextCheckingResult, in line: NSString) -> TimeInterval {
        let minutes = Double(line.substring(with: match.range(at: 1))) ?? 0
        let seconds = Double(line.substring(with: match.range(at: 2))) ?? 0
        let fraction = match.range(at: 3)
        guard fraction.location != NSNotFound, fraction.length > 0 else { return minutes * 60 + seconds }
        let digits = line.substring(with: fraction)
        return minutes * 60 + seconds + (Double(digits) ?? 0) / pow(10.0, Double(digits.count))
    }

    /// Parse the lyrics from the SRT files
    static func parseSRT(from srtString: String) -> Lyrics {
        let timePattern = "^(\\d{2}):(\\d{2}):(\\d{2}),(\\d{3}) --> (\\d{2}):(\\d{2}):(\\d{2}),(\\d{3})$"
        guard let timeRegex = try? NSRegularExpression(pattern: timePattern, options: .anchorsMatchLines) else { return [] }

        // Blocks are separated by blank lines: an index, the time line, then the subtitle text.
        let lyrics = normalizingNewlines(srtString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .compactMap { block -> LyricLine? in
                let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                guard lines.count >= 3,
                      let match = timeRegex.firstMatch(in: lines[1], range: NSRange(lines[1].startIndex..., in: lines[1]))
                else { return nil }
                let timeLine = lines[1] as NSString
                return LyricLine(
                    text: lines.dropFirst(2).joined(separator: "\n"),
                    startTime: srtTime(match, in: timeLine, firstGroup: 1),
                    endTime: srtTime(match, in: timeLine, firstGroup: 5)
                )
            }
        return lyrics.sorted { $0.startTime < $1.startTime }
    }

    /// `HH:MM:SS,mmm` in seconds, read from four consecutive capture groups.
    private static func srtTime(_ match: NSTextCheckingResult, in line: NSString, firstGroup: Int) -> TimeInterval {
        let part = { (offset: Int) in Double(line.substring(with: match.range(at: firstGroup + offset))) ?? 0 }
        return part(0) * 3600 + part(1) * 60 + part(2) + part(3) / 1000.0
    }
}
