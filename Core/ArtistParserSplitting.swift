//
//  ArtistParserSplitting.swift
//  Petrichor
//
//  Multi-artist tokenization, greedy known-artist separation, and deduplication for ArtistParser.
//

import Foundation

extension ArtistParser {
    static func parse(
        _ artistString: String,
        unknownPlaceholder: String = "Unknown Artist",
        role: String?
    ) -> [String] {
        let lookup = currentLookup(for: role)
        let cacheKey: String? = isolatedLibraryArtists.get() == nil
            ? "\(artistString)|\(unknownPlaceholder)|\(lookup.source.rawValue)|\(role ?? "")|\(lookup.generation)"
            : nil

        if let cacheKey, let cached = cachedParseResult(forKey: cacheKey) {
            return cached
        }
        if artistString.isEmpty {
            return cacheAndReturn([unknownPlaceholder], forKey: cacheKey)
        }

        let activeSeparators = lookup.source == .none ? safeSeparators : allSeparators
        if !containsAnySeparator(artistString, in: activeSeparators) {
            let trimmed = artistString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return cacheAndReturn([unknownPlaceholder], forKey: cacheKey) }
            return cacheAndReturn([lookup.resolvedName(for: trimmed) ?? trimmed], forKey: cacheKey)
        }

        let result = lookup.source == .none
            ? splitBySeparators([artistString], separators: activeSeparators)
            : parseWithKnownArtists(artistString, lookup: lookup)

        return cacheAndReturn(
            deduplicateArtists(result, unknownPlaceholder: unknownPlaceholder),
            forKey: cacheKey
        )
    }

    // MARK: - Known-Artist-Aware Parsing

    private static func parseWithKnownArtists(_ artistString: String, lookup: Lookup) -> [String] {
        if let resolved = lookup.resolvedName(for: artistString) {
            return [resolved]
        }

        let segments = splitBySeparators([artistString], separators: highConfidenceSeparators)
        var resolvedArtists: [String] = []
        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            resolvedArtists.append(contentsOf: resolveAmbiguousSeparators(trimmed, lookup: lookup))
        }
        return resolvedArtists
    }

    // MARK: - Ambiguous Separator Resolution

    private static func resolveAmbiguousSeparators(_ segment: String, lookup: Lookup) -> [String] {
        let (atoms, separators) = tokenizeAmbiguousSeparators(segment)
        if atoms.count <= 1 {
            return [lookup.resolvedName(for: segment) ?? segment]
        }

        var result: [String] = []
        var index = 0
        while index < atoms.count {
            if let (resolved, nextIndex) = matchLongestArtist(
                atoms: atoms, separators: separators, startingAt: index, lookup: lookup
            ) {
                result.append(resolved)
                index = nextIndex
            } else {
                let atom = atoms[index].trimmingCharacters(in: .whitespacesAndNewlines)
                if !atom.isEmpty {
                    result.append(lookup.resolvedName(for: atom) ?? atom)
                }
                index += 1
            }
        }
        return result
    }

    private static func matchLongestArtist(
        atoms: [String],
        separators: [String],
        startingAt start: Int,
        lookup: Lookup
    ) -> (resolved: String, nextIndex: Int)? {
        for end in stride(from: atoms.count - 1, through: start + 1, by: -1) {
            let candidate = reconstructSegment(atoms: atoms, separators: separators, from: start, to: end)
            if let resolved = lookup.resolvedName(for: candidate) {
                return (resolved, end + 1)
            }
        }
        return nil
    }

    private struct SeparatorMatch {
        let range: Range<String.Index>
        let separator: String
    }

    private static func tokenizeAmbiguousSeparators(_ segment: String) -> (atoms: [String], separators: [String]) {
        var matches: [SeparatorMatch] = []
        for separator in ambiguousSeparators {
            var searchStart = segment.startIndex
            while searchStart < segment.endIndex,
                  let range = segment.range(of: separator, options: .caseInsensitive, range: searchStart..<segment.endIndex) {
                matches.append(SeparatorMatch(range: range, separator: String(segment[range])))
                searchStart = range.upperBound
            }
        }
        guard !matches.isEmpty else { return ([segment], []) }
        return splitAtoms(segment: segment, matches: resolveOverlaps(matches))
    }

    private static func resolveOverlaps(_ matches: [SeparatorMatch]) -> [SeparatorMatch] {
        let sorted = matches.sorted {
            $0.range.lowerBound != $1.range.lowerBound
                ? $0.range.lowerBound < $1.range.lowerBound
                : $0.range.upperBound > $1.range.upperBound
        }
        var filtered: [SeparatorMatch] = []
        for match in sorted {
            if let last = filtered.last, match.range.lowerBound < last.range.upperBound {
                continue
            }
            filtered.append(match)
        }
        return filtered
    }

    private static func splitAtoms(
        segment: String,
        matches: [SeparatorMatch]
    ) -> (atoms: [String], separators: [String]) {
        var atoms: [String] = []
        var separatorStrings: [String] = []
        var currentStart = segment.startIndex

        for match in matches {
            atoms.append(String(segment[currentStart..<match.range.lowerBound]))
            separatorStrings.append(match.separator)
            currentStart = match.range.upperBound
        }
        atoms.append(String(segment[currentStart..<segment.endIndex]))
        return (atoms, separatorStrings)
    }

    private static func reconstructSegment(atoms: [String], separators: [String], from: Int, to: Int) -> String {
        var result = atoms[from]
        for index in from..<to {
            result += separators[index] + atoms[index + 1]
        }
        return result
    }

    // MARK: - Shared Helpers

    private static func containsAnySeparator(_ string: String, in separators: [String]) -> Bool {
        let lowercased = string.lowercased()
        return separators.contains { lowercased.contains($0.lowercased()) }
    }

    private static func splitBySeparators(_ input: [String], separators: [String]) -> [String] {
        var result = input
        for separator in separators {
            var newResult: [String] = []
            for segment in result {
                if segment.localizedCaseInsensitiveContains(separator) {
                    newResult.append(contentsOf: segment.components(separatedBy: separator, options: .caseInsensitive))
                } else {
                    newResult.append(segment)
                }
            }
            result = newResult
        }
        return result
    }

    private static func deduplicateArtists(_ artists: [String], unknownPlaceholder: String) -> [String] {
        let cleanedArtists = artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != unknownPlaceholder }

        var uniqueArtists: [String] = []
        var indexByNormalized: [String: Int] = [:]
        for artist in cleanedArtists {
            let normalized = normalizeArtistName(artist)
            if let index = indexByNormalized[normalized] {
                if artist.count > uniqueArtists[index].count {
                    uniqueArtists[index] = artist
                }
            } else {
                indexByNormalized[normalized] = uniqueArtists.count
                uniqueArtists.append(artist)
            }
        }
        return uniqueArtists.isEmpty ? [unknownPlaceholder] : uniqueArtists
    }
}

extension String {
    func components(separatedBy separator: String, options: String.CompareOptions) -> [String] {
        var result: [String] = []
        result.reserveCapacity(2)
        var currentIndex = self.startIndex

        while currentIndex < self.endIndex {
            if let range = self.range(of: separator, options: options, range: currentIndex..<self.endIndex) {
                result.append(String(self[currentIndex..<range.lowerBound]))
                currentIndex = range.upperBound
            } else {
                result.append(String(self[currentIndex..<self.endIndex]))
                break
            }
        }
        return result
    }
}
