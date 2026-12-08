import Foundation

// MARK: - Equalizer Preset

/// Available equalizer presets matching Apple Music presets
public enum EqualizerPreset: String, CaseIterable {
    case flat, acoustic, classical, dance, deep, electronic
    case hipHop = "hiphop"
    case increaseBass = "increasebass"
    case increaseTreble = "increasetreble"
    case increaseVocals = "increasevocals"
    case jazz, latin, loudness, lounge, piano, pop, rnb
    case reduceBass = "reducebass"
    case reduceTreble = "reducetreble"
    case rock
    case smallSpeakers = "smallspeakers"
    case spokenWord = "spokenword"
    case wow

    /// Gain values for 10 bands: 32Hz, 64Hz, 125Hz, 250Hz, 500Hz, 1kHz, 2kHz, 4kHz, 8kHz, 16kHz
    /// Values are in dB, range typically -12 to +12
    var gains: [Float] {
        config.gains
    }

    /// Human-readable display name for the preset
    var displayName: String {
        config.displayName
    }

    private var config: (gains: [Float], displayName: String) {
        switch self {
        case .flat: return ([0, 0, 0, 0, 0, 0, 0, 0, 0, 0], String(localized: "Flat"))
        case .acoustic: return ([5, 4, 3, 1, 2, 2, 3, 3, 3, 2], String(localized: "Acoustic"))
        case .rock: return ([4, 3, -1, -1, 1, 2, 3, 3, 3, 3], String(localized: "Rock"))
        case .pop: return ([-1, -1, 0, 2, 4, 4, 2, 0, -1, -1], String(localized: "Pop"))
        case .jazz: return ([3, 2, 1, 2, -1, -1, 0, 1, 2, 3], String(localized: "Jazz"))
        case .classical: return ([4, 3, 2, 0, 0, 0, -1, -2, -2, -3], String(localized: "Classical"))
        case .electronic: return ([6, 5, 3, 0, -2, 0, 2, 3, 4, 5], String(localized: "Electronic"))
        case .dance: return ([5, 6, 4, 0, 2, 3, 4, 3, 2, 1], String(localized: "Dance"))
        case .hipHop: return ([7, 6, 3, 2, -1, -1, 1, 2, 3, 4], String(localized: "Hip-Hop"))
        case .rnb: return ([6, 5, 2, -1, -2, 1, 2, 2, 3, 4], String(localized: "R&B"))
        case .latin: return ([4, 3, 0, 0, -1, -1, 2, 3, 4, 5], String(localized: "Latin"))
        case .increaseBass: return ([8, 7, 6, 4, 2, 0, 0, 0, 0, 0], String(localized: "Bass Booster"))
        case .reduceBass: return ([-6, -5, -4, -2, -1, 0, 0, 0, 0, 0], String(localized: "Bass Reducer"))
        case .increaseTreble: return ([0, 0, 0, 0, 0, 2, 4, 6, 7, 8], String(localized: "Treble Booster"))
        case .reduceTreble: return ([0, 0, 0, 0, 0, -1, -2, -4, -5, -6], String(localized: "Treble Reducer"))
        case .increaseVocals: return ([-2, -1, -1, 1, 3, 4, 4, 3, 1, 0], String(localized: "Vocal Booster"))
        case .deep: return ([7, 6, 4, 2, 1, -1, -2, -3, -3, -4], String(localized: "Deep"))
        case .lounge: return ([-3, -2, -1, 1, 3, 2, 0, -1, 2, 1], String(localized: "Lounge"))
        case .piano: return ([-1, 0, 1, 2, 3, 2, 1, 3, 4, 3], String(localized: "Piano"))
        case .spokenWord: return ([-3, -2, 0, 1, 3, 4, 4, 3, 2, 0], String(localized: "Spoken Word"))
        case .smallSpeakers: return ([5, 4, 3, 2, 1, 0, -1, -2, -2, -3], String(localized: "Small Speakers"))
        case .loudness: return ([6, 4, 0, 0, 0, 0, -1, 3, 5, 6], String(localized: "Loudness"))
        case .wow: return ([8, 7, 5, 2, 1, 1, 2, 3, 4, 3], String(localized: "Wow"))
        }
    }
}

// MARK: - Equalizer Frequencies

/// Standard 10-band equalizer frequencies
public enum EqualizerFrequency: Float, CaseIterable {
    case hz32 = 32, hz64 = 64, hz125 = 125, hz250 = 250, hz500 = 500
    case hz1000 = 1000, hz2000 = 2000, hz4000 = 4000, hz8000 = 8000, hz16000 = 16000

    /// Human-readable label for the frequency
    var label: String {
        rawValue >= 1000 ? "\(Int(rawValue / 1000))K" : "\(Int(rawValue))"
    }
}
