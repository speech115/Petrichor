//
//  DiscoverRNG.swift
//  Petrichor
//
//  Deterministic SplitMix64 PRNG used by DiscoverSelector.
//

import Foundation

struct SplitMix64 {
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
