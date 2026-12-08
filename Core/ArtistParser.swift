import Foundation
import os

enum ArtistParser {
    static let highConfidenceSeparators = [
        " feat. ", " feat ", " featuring ", " ft. ", " ft ",
        ";", "、"
    ]

    // Note: " / " must come before "/" so the longer match is preferred in tokenization.
    static let ambiguousSeparators = [
        " & ", " and ", " x ", " X ", " vs. ", " vs ",
        ", ", " with ", " / ", "/", "／"
    ]

    private static let unsafeSeparators: Set<String> = ["/"]
    private static let safeAmbiguousSeparators = ambiguousSeparators.filter { !unsafeSeparators.contains($0) }
    static let allSeparators = highConfidenceSeparators + ambiguousSeparators
    static let safeSeparators = highConfidenceSeparators + safeAmbiguousSeparators

    enum LookupSource: String {
        case none = "plain"
        case bundled = "known"
        case library
    }

    private struct Caches {
        var parse: [String: [String]] = [:]
        var normalize: [String: String] = [:]
    }
    private static let caches = OSAllocatedUnfairLock(initialState: Caches())

    private static let initialsRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"(\b[a-z][.\s]*)+"#, options: [])
    }()

    private static let extraSpacesRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"\s+"#, options: [])
    }()

    private struct KnownArtistsState {
        var knownArtists = Set<String>()
        var knownArtistsRetainCount = 0
        var libraryArtists: [String: [String: String]] = [:]
        var lookupGeneration = 0
    }
    private static let knownArtistsState = OSAllocatedUnfairLock(initialState: KnownArtistsState())

    /// Test seam: a lookup that replaces the global state for the current task only.
    static let isolatedLibraryArtists = TaskLocal<[String: [String: String]]?>(wrappedValue: nil)

    /// Load known artists from the bundled text file into memory.
    /// Reference-counted: each call must be balanced by exactly one `unloadKnownArtists()`.
    static func loadKnownArtists() {
        let result = knownArtistsState.withLock { state -> (loadedCount: Int, fileName: String?, warning: String?) in
            state.knownArtistsRetainCount += 1
            guard state.knownArtists.isEmpty else { return (0, nil, nil) }

            guard let url = findKnownArtistsFile() else {
                return (0, nil, "No known artists data file found in bundle")
            }
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                return (0, nil, "Failed to read known artists file: \(url.lastPathComponent)")
            }

            state.knownArtists = Set(
                content.components(separatedBy: .newlines).lazy
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            )
            state.lookupGeneration += 1
            return (state.knownArtists.count, url.lastPathComponent, nil)
        }

        if result.loadedCount > 0 {
            clearParseCache()
            Logger.info("Loaded \(result.loadedCount) known artists from \(result.fileName ?? "bundle")")
        } else if let warning = result.warning {
            Logger.warning(warning)
        }
    }

    /// Release known artists from memory after scanning completes.
    static func unloadKnownArtists() {
        let unloadedCount = knownArtistsState.withLock { state -> Int in
            state.knownArtistsRetainCount = max(state.knownArtistsRetainCount - 1, 0)
            guard state.knownArtistsRetainCount == 0, !state.knownArtists.isEmpty else { return 0 }

            let count = state.knownArtists.count
            state.knownArtists.removeAll()
            state.lookupGeneration += 1
            return count
        }

        guard unloadedCount > 0 else { return }
        clearParseCache()
        Logger.info("Unloaded \(unloadedCount) known artists from memory")
    }

    /// Replace the library-artist lookup: role (`TrackArtist.Role`) to normalized name to canonical artist name.
    static func setLibraryArtists(_ namesByRole: [String: [String: String]]) {
        let changed = knownArtistsState.withLock { state -> Bool in
            guard state.libraryArtists != namesByRole else { return false }
            state.libraryArtists = namesByRole
            state.lookupGeneration += 1
            return true
        }

        guard changed else { return }
        clearParseCache()
        let total = namesByRole.values.reduce(0) { $0 + $1.count }
        Logger.info("Artist lookup updated with \(total) library names across \(namesByRole.count) roles")
    }

    struct Lookup {
        let source: LookupSource
        let generation: Int
        private let bundled: Set<String>
        private let library: [String: String]

        init(source: LookupSource, generation: Int, bundled: Set<String> = [], library: [String: String] = [:]) {
            self.source = source
            self.generation = generation
            self.bundled = bundled
            self.library = library
        }

        func resolvedName(for candidate: String) -> String? {
            guard source != .none else { return nil }
            let normalized = normalizeArtistName(candidate)
            guard !normalized.isEmpty else { return nil }
            if let canonical = library[normalized] { return canonical }
            return bundled.contains(normalized) ? candidate.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
    }

    static func currentLookup(for role: String?) -> Lookup {
        if let isolated = isolatedLibraryArtists.get() {
            let names = role.flatMap { isolated[$0] } ?? [:]
            return names.isEmpty
                ? Lookup(source: .none, generation: 0)
                : Lookup(source: .library, generation: 0, library: names)
        }
        return knownArtistsState.withLock { state in
            let names = role.flatMap { state.libraryArtists[$0] } ?? [:]
            if !state.knownArtists.isEmpty {
                return Lookup(
                    source: .bundled, generation: state.lookupGeneration, bundled: state.knownArtists, library: names
                )
            }
            if !names.isEmpty {
                return Lookup(source: .library, generation: state.lookupGeneration, library: names)
            }
            return Lookup(source: .none, generation: state.lookupGeneration)
        }
    }

    static func cachedNormalizedName(_ name: String) -> String? {
        caches.withLock { $0.normalize[name] }
    }

    static func cacheNormalizedName(_ normalized: String, for name: String) {
        caches.withLock { $0.normalize[name] = normalized }
    }

    static func cachedParseResult(forKey key: String) -> [String]? {
        caches.withLock { $0.parse[key] }
    }

    static func cacheAndReturn(_ result: [String], forKey key: String?) -> [String] {
        if let key { caches.withLock { $0.parse[key] = result } }
        return result
    }

    private static func clearParseCache() {
        caches.withLock { $0.parse.removeAll() }
    }

    private static func findKnownArtistsFile() -> URL? {
        guard let resourcePath = Bundle.main.resourcePath else { return nil }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: resourcePath), includingPropertiesForKeys: nil
        ) else { return nil }

        return contents
            .filter {
                $0.lastPathComponent.hasPrefix("known_artists_") &&
                $0.lastPathComponent.hasSuffix(".txt") &&
                $0.lastPathComponent != About.knownArtistsSampleFile
            }
            .max { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Normalization

    static func normalizeArtistName(_ name: String) -> String {
        if let cached = cachedNormalizedName(name) {
            return cached
        }

        var normalized = collapseExtraSpaces(in: name.lowercased())
        normalized = collapseInitials(in: normalized)
        normalized = normalized
            .replacingOccurrences(of: " - ", with: "-")
            .replacingOccurrences(of: " -", with: "-")
            .replacingOccurrences(of: "- ", with: "-")
        normalized = collapseExtraSpaces(in: normalized)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        cacheNormalizedName(normalized, for: name)
        return normalized
    }

    private static func collapseExtraSpaces(in value: String) -> String {
        guard let regex = extraSpacesRegex else { return value }
        let range = NSRange(value.startIndex..., in: value)
        return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: " ")
    }

    private static func collapseInitials(in value: String) -> String {
        guard let regex = initialsRegex else { return value }
        var result = value
        let range = NSRange(result.startIndex..., in: result)
        for match in regex.matches(in: result, options: [], range: range).reversed() {
            guard let matchRange = Range(match.range, in: result) else { continue }
            let cleaned = String(result[matchRange])
                .replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: " ", with: "")
            result.replaceSubrange(matchRange, with: cleaned)
        }
        return result
    }
}
