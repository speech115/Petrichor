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

    private struct SelectionContext {
        let now: Date
        let cooldown: TimeInterval
        let artistLastShown: [String: Date]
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
        let context = SelectionContext(
            now: now,
            cooldown: cooldownInterval,
            artistLastShown: buildArtistLastShownMap(from: candidates)
        )
        let baseEligible = candidates.filter {
            !$0.isDuplicate && !$0.isFavorite && $0.discoverHeardAt == nil && !explicitExclusions.contains($0.trackId)
        }
        let unplayedAll = baseEligible.filter { $0.playCount == 0 }
        let forgottenAll = baseEligible.filter { candidate in
            guard (1...2).contains(candidate.playCount) else { return false }
            return candidate.lastPlayedDate.map { now.timeIntervalSince($0) >= forgottenMinAge } ?? true
        }

        let forgottenTarget = min(forgottenAll.count, max(0, Int((Double(limit) * forgottenRatio).rounded())))
        let unplayedTarget = limit - forgottenTarget
        var state = SelectionState()

        let pickedUnplayed = pickPool(unplayedAll, count: unplayedTarget, context: context, state: &state, rng: &rng)
        let pickedForgotten = pickPool(forgottenAll, count: forgottenTarget, context: context, state: &state, rng: &rng)
        var combined = interleave(primary: pickedUnplayed, secondary: pickedForgotten)

        if combined.count < limit {
            combined.append(
                contentsOf: pickPool(baseEligible, count: limit - combined.count, context: context, state: &state, rng: &rng)
            )
        }
        return combined.map(\.trackId)
    }

    private static func pickPool(
        _ candidates: [DiscoverCandidate],
        count: Int,
        context: SelectionContext,
        state: inout SelectionState,
        rng: inout SplitMix64
    ) -> [DiscoverCandidate] {
        let pool = cooledDownPool(from: candidates, target: count, now: context.now, cooldown: context.cooldown)
        return pickDiverse(
            from: pool,
            count: count,
            now: context.now,
            artistLastShown: context.artistLastShown,
            state: &state,
            rng: &rng
        )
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
                let eligible = shuffled.filter { isEligible($0, artistCap: artistCap, state: state) }
                guard !eligible.isEmpty else { break }

                let best = pickHighestScored(
                    in: eligible.prefix(min(eligible.count, 60)),
                    now: now,
                    artistLastShown: artistLastShown,
                    state: state,
                    rng: &rng
                )
                recordPick(best, into: &picked, state: &state)
            }
            if picked.count >= count { break }
        }
        return picked
    }

    private static func isEligible(
        _ candidate: DiscoverCandidate,
        artistCap: Int,
        state: SelectionState
    ) -> Bool {
        guard !state.usedTrackIds.contains(candidate.trackId) else { return false }
        guard (state.artistCounts[candidate.primaryArtistKey] ?? 0) < artistCap else { return false }
        if artistCap == 1, let album = candidate.albumKey, (state.albumCounts[album] ?? 0) >= 1 {
            return false
        }
        return true
    }

    private static func recordPick(
        _ candidate: DiscoverCandidate,
        into picked: inout [DiscoverCandidate],
        state: inout SelectionState
    ) {
        picked.append(candidate)
        state.usedTrackIds.insert(candidate.trackId)
        state.artistCounts[candidate.primaryArtistKey, default: 0] += 1
        if let album = candidate.albumKey {
            state.albumCounts[album, default: 0] += 1
        }
        state.folderCounts[candidate.folderKey, default: 0] += 1
        state.pickedTotal += 1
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
