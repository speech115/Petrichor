import Foundation
import GRDB
import PetrichorCore

enum LyricsLoader {
    /// Load structured lyrics for a track
    /// - Parameters:
    ///   - track: The track to load lyrics for
    ///   - dbQueue: Database queue for fetching embedded lyrics
    ///   - databaseManager: Database manager for online lyrics storage (optional)
    /// - Returns: Tuple containing parsed lyrics lines and source type
    static func loadLyrics(
        for track: Track,
        using dbQueue: any DatabaseReader,
        databaseManager: DatabaseManager? = nil
    ) async throws -> (lyrics: [LyricLine], source: LyricsSource, fullTrack: FullTrack?) {
        var lines: [LyricLine]?
        var source: LyricsSource = .none
        
        // 1. External LRC/SRT files
        if let external = try? loadExternalLyrics(for: track) {
            lines = external.lyrics
            source = external.source
        }
        
        // 2. Embedded lyrics from database
        let fullTrack = try? await track.fullTrack(using: dbQueue)
        if lines == nil,
           let fullTrack = fullTrack,
           let embeddedText = fullTrack.extendedMetadata?.lyrics,
           !embeddedText.isEmpty {
            lines = parseAnyLyrics(embeddedText)
            source = .embedded
        }
        
        // 3. Online lyrics
        if lines == nil,
           let fullTrack = fullTrack,
           let databaseManager = databaseManager,
           let onlineText = try await LyricsManager.shared.fetchLyrics(for: fullTrack, using: databaseManager) {
            lines = parseAnyLyrics(onlineText)
            source = .online
        }

        try Task.checkCancellation()
        
        // Fallback to empty array
        return (lines ?? [], source, fullTrack)
    }
    
    // MARK: - External files
    
    private static func loadExternalLyrics(for track: Track) throws -> (lyrics: [LyricLine], source: LyricsSource)? {
        let baseURL = track.url.deletingPathExtension()
        
        // LRC
        let lrcURL = baseURL.appendingPathExtension("lrc")
        if FileManager.default.fileExists(atPath: lrcURL.path),
           let content = loadFileWithEncodingDetection(lrcURL),
           !content.isEmpty {
            let parsed = LyricLine.parseLRC(from: content)
            if !parsed.isEmpty {
                return (parsed, .lrc)
            }
        }
        
        // SRT
        let srtURL = baseURL.appendingPathExtension("srt")
        if FileManager.default.fileExists(atPath: srtURL.path),
           let content = loadFileWithEncodingDetection(srtURL),
           !content.isEmpty {
            let parsed = LyricLine.parseSRT(from: content)
            if !parsed.isEmpty {
                return (parsed, .srt)
            }
        }
        
        return nil
    }
    
    // MARK: - Helpers

    /// Try to parse as LRC first, then fallback to plain text lines
    static func parseAnyLyrics(_ raw: String) -> [LyricLine] {
        // Attempt LRC parsing (covers embedded/online that already have timestamps)
        let lrcResult = LyricLine.parseLRC(from: raw)
        if !lrcResult.isEmpty {
            return lrcResult
        }
        
        // Plain text: split on CR, LF or CRLF (iTunes writes CR), each line with startTime=0
        let rawLines = LyricLine.normalizingNewlines(raw).components(separatedBy: "\n")
        return rawLines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { LyricLine(text: $0, startTime: 0, endTime: nil) }
    }

    /// Load file content with automatic encoding detection, trying precise and
    /// multi-byte encodings first and Western single-byte catch-alls last.
    private static func loadFileWithEncodingDetection(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }

        let builtInEncodings: [String.Encoding] = [
            .utf8,
            .utf16,
            .utf16BigEndian,
            .utf16LittleEndian,
            .shiftJIS,
            .japaneseEUC,
        ]
        if let decoded = decodeFirstMatching(builtInEncodings, from: data) {
            return decoded
        }
        if let decoded = decodeMultiByteIANACharsets(from: data) {
            return decoded
        }
        return decodeFirstMatching([.isoLatin1, .windowsCP1252], from: data)
    }

    private static func decodeFirstMatching(_ encodings: [String.Encoding], from data: Data) -> String? {
        for encoding in encodings {
            if let content = String(data: data, encoding: encoding) {
                return content
            }
        }
        return nil
    }

    private static func decodeMultiByteIANACharsets(from data: Data) -> String? {
        let ianaNames = ["EUC-KR", "GBK", "BIG5", "ISO-2022-JP"]
        for name in ianaNames {
            let cfEnc = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cfEnc != kCFStringEncodingInvalidId else { continue }
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let content = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) {
                return content
            }
        }
        return nil
    }
}

enum LyricsSource {
    case lrc
    case srt
    case embedded
    case online
    case none
}
