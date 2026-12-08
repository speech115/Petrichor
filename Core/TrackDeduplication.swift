import Foundation

/// Canonical song identity and duplicate-group clustering shared by database
/// duplicate detection and search result collapsing.
enum TrackDeduplication {
    /// Maximum duration gap (seconds) between two copies of the same recording
    /// for them to land in one duplicate cluster without rounding-boundary splits.
    static let defaultDurationTolerance: Double = 4.0

    /// Canonical key combining NFC/casefolded title (with `feat.` clauses removed
    /// and version qualifiers preserved) and sorted normalized artist tokens.
    static func canonicalKey(for track: Track) -> String {
        canonicalKey(title: track.title, artist: track.artist)
    }

    static func canonicalKey(title: String, artist: String) -> String {
        let normalizedTitle = normalizeTitle(title)
        let normalizedArtists = normalizeArtists(artist)
        return "\(normalizedTitle)|\(normalizedArtists)"
    }

    /// Groups tracks that represent the same song within `maxDurationDelta` seconds.
    /// Order-independent: tracks are sorted by duration before clustering so input
    /// order never changes cluster membership.
    static func duplicateGroups(
        from tracks: [Track],
        maxDurationDelta: Double = defaultDurationTolerance
    ) -> [[Track]] {
        var byKey: [String: [Track]] = [:]
        for track in tracks {
            let key = canonicalKey(for: track)
            guard !key.hasPrefix("|") else { continue }
            byKey[key, default: []].append(track)
        }

        return byKey.values
            .filter { $0.count > 1 }
            .flatMap { clusterByDuration($0, maxDurationDelta: maxDurationDelta) }
    }

    private static func clusterByDuration(
        _ bucket: [Track],
        maxDurationDelta: Double
    ) -> [[Track]] {
        let sorted = bucket.sorted {
            let d0 = HelperUtils.sanitizedDuration($0.duration)
            let d1 = HelperUtils.sanitizedDuration($1.duration)
            if d0 != d1 { return d0 < d1 }
            return ($0.trackId ?? .max) < ($1.trackId ?? .max)
        }

        var groups: [[Track]] = []
        var current: [Track] = []
        var previousDuration: Double?
        for track in sorted {
            let duration = HelperUtils.sanitizedDuration(track.duration)
            if let prev = previousDuration, duration - prev > maxDurationDelta {
                if current.count > 1 { groups.append(current) }
                current = [track]
            } else {
                current.append(track)
            }
            previousDuration = duration
        }
        if current.count > 1 { groups.append(current) }
        return groups
    }

    // MARK: - Normalization

    private static let featClausePattern = #"(?i)[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\b[^\)\]]*[\)\]]|\b(?:feat\.?|ft\.?|featuring)\b[^(\[]*"#
    private static let artistSplitPattern = #"(?i)\s*(?:,|;|&|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|/)\s*"#

    private static func normalizeTitle(_ raw: String) -> String {
        let folded = canonicalFold(raw)
        let withoutFeat = folded.replacingOccurrences(
            of: featClausePattern,
            with: " ",
            options: .regularExpression
        )
        return alphanumerics(withoutFeat)
    }

    private static func normalizeArtists(_ raw: String) -> String {
        let folded = canonicalFold(raw)
        let replaced = folded.replacingOccurrences(
            of: artistSplitPattern,
            with: "\u{001F}",
            options: .regularExpression
        )
        let tokens = Set(
            replaced
                .split(separator: "\u{001F}")
                .map(alphanumerics)
                .filter { !$0.isEmpty }
        )
        return tokens.sorted().joined(separator: "+")
    }

    private static func canonicalFold(_ text: String) -> String {
        text
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func alphanumerics(_ text: some StringProtocol) -> String {
        String(
            text.unicodeScalars
                .filter(CharacterSet.alphanumerics.contains)
                .map(Character.init)
        )
    }
}
