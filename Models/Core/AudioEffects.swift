import Foundation

/// The user's sound settings, one value from the Equalizer window down to the
/// backend. Persisted under the same `UserDefaults` keys it always used.
struct AudioEffects: Equatable {
    enum Curve: Hashable {
        case preset(EqualizerPreset)
        case custom
    }

    var eqEnabled = false
    var stereoWidening = false
    var curve = Curve.preset(.flat)
    /// The user's own curve, kept while a preset is selected so Custom brings it back.
    var customGains = EqualizerPreset.flat.gains
    /// User-facing preamp in dB, -12...12.
    var preamp: Float = 0

    /// The ten band gains the selected curve plays.
    var gains: [Float] {
        switch curve {
        case .preset(let preset): preset.gains
        case .custom: customGains
        }
    }

    /// The gains the engine applies: a disabled EQ is flat, so preamp and width stay live.
    var engineGains: [Float] {
        eqEnabled ? gains : EqualizerPreset.flat.gains
    }

    /// The preamp the engine applies. Positive EQ boosts eat digital headroom, so
    /// the largest boost plus 1 dB is taken back off the user's preamp.
    var enginePreamp: Float {
        let boost = eqEnabled ? max(gains.max() ?? 0, 0) : 0
        return min(max(preamp, -12), 12) - (boost > 0 ? boost + 1 : 0)
    }
}

extension AudioEffects {
    private enum Key {
        static let eqEnabled = "eqEnabled"
        static let stereoWidening = "stereoWideningEnabled"
        static let preset = "eqPreset"
        static let customGains = "customEQGains"
        static let preamp = "preampGain"
        static let custom = "custom"
    }

    init(defaults: UserDefaults) {
        eqEnabled = defaults.bool(forKey: Key.eqEnabled)
        stereoWidening = defaults.bool(forKey: Key.stereoWidening)
        if let gains = defaults.array(forKey: Key.customGains) as? [Float], gains.count == 10 {
            customGains = gains
        }
        switch defaults.string(forKey: Key.preset) {
        case Key.custom: curve = .custom
        case let raw?: curve = .preset(EqualizerPreset(rawValue: raw) ?? .flat)
        case nil: curve = .preset(.flat)
        }
        preamp = defaults.float(forKey: Key.preamp)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(eqEnabled, forKey: Key.eqEnabled)
        defaults.set(stereoWidening, forKey: Key.stereoWidening)
        defaults.set(customGains, forKey: Key.customGains)
        switch curve {
        case .preset(let preset): defaults.set(preset.rawValue, forKey: Key.preset)
        case .custom: defaults.set(Key.custom, forKey: Key.preset)
        }
        defaults.set(preamp, forKey: Key.preamp)
    }
}
