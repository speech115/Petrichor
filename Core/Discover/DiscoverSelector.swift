import Foundation

/// Lightweight projection of a library track used by `DiscoverSelector`.
struct DiscoverCandidate: Sendable, Equatable {
    let trackId: Int64
    let primaryArtistKey: String
    let albumKey: String?
    let folderKey: String
    let playCount: Int
    let isFavorite: Bool
    let isDuplicate: Bool
    let lastPlayedDate: Date?
    let discoverHeardAt: Date?
    let discoverLastShownAt: Date?
}

/// Pure, deterministic V3 Discover ("Открытия") selector:
/// - 80% unplayed + 20% forgotten gems (`playCount` 1–2, not played recently, not favorited)
/// - Hard cap ≤ 1 track per primary artist and ≤ 1 per known album (relaxes only if pool < limit)
/// - MMR-style recency spacing on artists + folder diversity penalty
/// - Cooldown window on recently shown tracks across devices
enum DiscoverSelector {
    static let defaultForgottenRatio: Double = 0.20
    static let defaultCooldownInterval: TimeInterval = 14 * 86_400
    static let defaultForgottenMinAge: TimeInterval = 30 * 86_400

    static func primaryArtistKey(from rawArtist: String) -> String {
        let folded = rawArtist
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let splitPattern = #"(?i)\s*(?:,|;|&|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|/)\s*"#
        let firstSegment = folded
            .replacingOccurrences(of: splitPattern, with: "\u{001F}", options: .regularExpression)
            .split(separator: "\u{001F}")
            .first
            .map(String.init) ?? folded
        let key = String(
            firstSegment.unicodeScalars
                .filter(CharacterSet.alphanumerics.contains)
                .map(Character.init)
        )
        return key.isEmpty ? "unknown" : key
    }

    static func select(
        from candidates: [DiscoverCandidate],
        limit: Int,
        excluding explicitExclusions: Set<Int64> = [],
        now: Date = Date(),
        forgottenRatio: Double = defaultForgottenRatio,
        cooldownInterval: TimeInterval = defaultCooldownInterval,
        forgottenMinAge: TimeInterval = defaultForgottenMinAge,
        seed: UInt64? = nil
    ) -> [Int64] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        var rng = SplitMix64(seed: seed ?? UInt64.random(in: 1...UInt64.max))
        let artistLastShown = buildArtistLastShownMap(from: candidates)

        let baseEligible = candidates.filter {
            !$0.isDuplicate
                && !$0.isFavorite
                && $0.discoverHeardAt == nil
                && !explicitExclusions.contains($0.trackId)
        }

        let unplayedAll = baseEligible.filter { $0.playCount == 0 }
        let forgottenAll = baseEligible.filter { candidate in
            guard (1...2).contains(candidate.playCount) else { return false }
            guard let lastPlayed = candidate.lastPlayedDate else { return true }
            return now.timeIntervalSince(lastPlayed) >= forgottenMinAge
        }

        let forgottenTarget = min(
            forgottenAll.count,
            max(0, Int((Double(limit) * forgottenRatio).rounded()))
        )
        let unplayedTarget = limit - forgottenTarget

        let unplayedPool = cooledDownPool(from: unplayedAll, target: unplayedTarget, now: now, cooldown: cooldownInterval)
        let forgottenPool = cooledDownPool(from: forgottenAll, target: forgottenTarget, now: now, cooldown: cooldownInterval)

        var state = SelectionState()
        let pickedUnplayed = pickDiverse(
            from: unplayedPool,
            count: unplayedTarget,
            now: now,
            artistLastShown: artistLastShown,
            state: &state,
            rng: &rng
        )
        let pickedForgotten = pickDiverse(
            from: forgottenPool,
            count: forgottenTarget,
            now: now,
            artistLastShown: artistLastShown,
            state: &state,
            rng: &rng
        )

        var combined = interleave(primary: pickedUnplayed, secondary: pickedForgotten)

        // Top up if either bucket had fewer items than its quota.
        if combined.count < limit {
            let remaining = limit - combined.count
            let fallbackPool = cooledDownPool(from: baseEligible, target: remaining, now: now, cooldown: cooldownInterval)
            let extras = pickDiverse(
                from: fallbackPool,
                count: remaining,
                now: now,
                artistLastShown: artistLastShown,
                state: &state,
                rng: &rng
            )
            combined.append(contentsOf: extras)
        }

        return combined.map(\.trackId)
    }

    // MARK: - Helpers

    private struct SelectionState {
        var usedTrackIds: Set<Int64> = []
        var artistCounts: [String: Int] = [:]
        var albumCounts: [String: Int] = [:]
        var folderCounts: [String: Int] = [:]
        var pickedTotal: Int = 0
    }

    private static func buildArtistLastShownMap(from candidates: [DiscoverCandidate]) -> [String: Date] {
        var map: [String: Date] = [:]
        for candidate in candidates {
            guard let shown = candidate.discoverLastShownAt else { continue }
            if let existing = map[candidate.primaryArtistKey] {
                if shown > existing { map[candidate.primaryArtistKey] = shown }
            } else {
                map[candidate.primaryArtistKey] = shown
            }
        }
        return map
    }

    private static func cooledDownPool(
        from pool: [DiscoverCandidate],
        target: Int,
        now: Date,
        cooldown: TimeInterval
    ) -> [DiscoverCandidate] {
        guard target > 0 else { return [] }
        let strict = pool.filter { candidate in
            guard let shown = candidate.discoverLastShownAt else { return true }
            return now.timeIntervalSince(shown) >= cooldown
        }
        if strict.count >= target { return strict }

        let shortCooldown = min(cooldown, 2 * 86_400)
        let relaxed = pool.filter { candidate in
            guard let shown = candidate.discoverLastShownAt else { return true }
            return now.timeIntervalSince(shown) >= shortCooldown
        }
        return relaxed.count >= target ? relaxed : pool
    }

    private static func pickDiverse(
        from pool: [DiscoverCandidate],
        count: Int,
        now: Date,
        artistLastShown: [String: Date],
        state: inout SelectionState,
        rng: inout SplitMix64
    ) -> [DiscoverCandidate] {
        guard count > 0, !pool.isEmpty else { return [] }

        var shuffled = pool
        rng.shuffle(&shuffled)
        var picked: [DiscoverCandidate] = []
        picked.reserveCapacity(count)

        for artistCap in [1, 2, Int.max] {
            while picked.count < count {
                let eligible = shuffled.filter { candidate in
                    guard !state.usedTrackIds.contains(candidate.trackId) else { return false }
                    guard (state.artistCounts[candidate.primaryArtistKey] ?? 0) < artistCap else { return false }
                    if artistCap == 1, let album = candidate.albumKey, (state.albumCounts[album] ?? 0) >= 1 {
                        return false
                    }
                    return true
                }
                guard !eligible.isEmpty else { break }

                let sampleCount = min(eligible.count, 60)
                let best = pickHighestScored(
                    in: eligible.prefix(sampleCount),
                    now: now,
                    artistLastShown: artistLastShown,
                    state: state,
                    rng: &rng
                )

                picked.append(best)
                state.usedTrackIds.insert(best.trackId)
                state.artistCounts[best.primaryArtistKey, default: 0] += 1
                if let album = best.albumKey {
                    state.albumCounts[album, default: 0] += 1
                }
                state.folderCounts[best.folderKey, default: 0] += 1
                state.pickedTotal += 1
            }
            if picked.count >= count { break }
        }

        return picked
    }

    private static func pickHighestScored(
        in slice: ArraySlice<DiscoverCandidate>,
        now: Date,
        artistLastShown: [String: Date],
        state: SelectionState,
        rng: inout SplitMix64
    ) -> DiscoverCandidate {
        var best = slice[slice.startIndex]
        var bestScore = -Double.greatestFiniteMagnitude
        let denom = Double(max(1, state.pickedTotal + 1))

        for candidate in slice {
            let daysSinceArtist: Double
            if let last = artistLastShown[candidate.primaryArtistKey] {
                daysSinceArtist = min(max(0, now.timeIntervalSince(last) / 86_400), 14.0)
            } else {
                daysSinceArtist = 14.0
            }
            let folderShare = Double(state.folderCounts[candidate.folderKey] ?? 0) / denom
            let jitter = rng.nextUnitDouble() * 1.2
            let score = daysSinceArtist * 1.0 - folderShare * 3.0 + jitter
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }
        return best
    }

    private static func interleave(
        primary: [DiscoverCandidate],
        secondary: [DiscoverCandidate]
    ) -> [DiscoverCandidate] {
        guard !secondary.isEmpty else { return primary }
        guard !primary.isEmpty else { return secondary }

        let total = primary.count + secondary.count
        var result: [DiscoverCandidate] = []
        result.reserveCapacity(total)

        let step = max(1, total / secondary.count)
        var pIndex = 0
        var sIndex = 0
        for slot in 0..<total {
            let takeSecondary = sIndex < secondary.count && ((slot + 1).isMultiple(of: step) || pIndex >= primary.count)
            if takeSecondary {
                result.append(secondary[sIndex])
                sIndex += 1
            } else if pIndex < primary.count {
                result.append(primary[pIndex])
                pIndex += 1
            }
        }
        return result
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnitDouble() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for idx in stride(from: array.count - 1, through: 1, by: -1) {
            let swapIndex = Int(next() % UInt64(idx + 1))
            if idx != swapIndex {
                array.swapAt(idx, swapIndex)
            }
        }
    }
}
