//
// Automation App Intents - Intents
//
// The App Intents exposed to Shortcuts / Spotlight / Siri. Each is a thin
// adapter: it forwards to AutomationManager.shared on the main actor and returns.
// Transport/query intents run in-process (openAppWhenRun = false) and no-op
// gracefully when nothing is playing; content intents set openAppWhenRun = true
// so a cold app can satisfy "play <something>".
//

import AppIntents
import Foundation

// MARK: - Transport

struct PlayPauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Toggles playback in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.playPause()
        return .result()
    }
}

struct PlayIntent: AppIntent {
    static var title: LocalizedStringResource = "Play"
    static var description = IntentDescription("Resumes playback in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.play()
        return .result()
    }
}

struct PauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause"
    static var description = IntentDescription("Pauses playback in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.pause()
        return .result()
    }
}

struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var description = IntentDescription("Skips to the next track in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.nextTrack()
        return .result()
    }
}

struct PreviousTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var description = IntentDescription("Returns to the previous track in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.previousTrack()
        return .result()
    }
}

struct SeekIntent: AppIntent {
    static var title: LocalizedStringResource = "Seek to Position"
    static var description = IntentDescription("Seeks the current track to a position, in seconds.")
    static var openAppWhenRun = false

    @Parameter(title: "Seconds", default: 0)
    var seconds: Double

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.seek(toSeconds: seconds)
        return .result()
    }
}

struct SkipForwardIntent: AppIntent {
    static var title: LocalizedStringResource = "Skip Forward"
    static var description = IntentDescription("Jumps forward in the current track.")
    static var openAppWhenRun = false

    @Parameter(title: "Seconds", default: 15)
    var seconds: Double

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.skip(bySeconds: abs(seconds))
        return .result()
    }
}

struct SkipBackIntent: AppIntent {
    static var title: LocalizedStringResource = "Skip Back"
    static var description = IntentDescription("Jumps backward in the current track.")
    static var openAppWhenRun = false

    @Parameter(title: "Seconds", default: 15)
    var seconds: Double

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.skip(bySeconds: -abs(seconds))
        return .result()
    }
}

struct SetVolumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Volume"
    static var description = IntentDescription("Sets the playback volume (0-100).")
    static var openAppWhenRun = false

    @Parameter(title: "Volume (0-100)", default: 50)
    var level: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.setVolume(percent: level)
        return .result()
    }
}

struct ToggleShuffleIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Shuffle"
    static var description = IntentDescription("Turns shuffle on or off in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.toggleShuffle()
        return .result()
    }
}

struct SetShuffleIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Shuffle"
    static var description = IntentDescription("Enables or disables shuffle in Petrichor.")
    static var openAppWhenRun = false

    @Parameter(title: "Shuffle Enabled")
    var enabled: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.setShuffle(enabled)
        return .result()
    }
}

struct SetRepeatModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Repeat Mode"
    static var description = IntentDescription("Sets the repeat mode in Petrichor.")
    static var openAppWhenRun = false

    @Parameter(title: "Repeat Mode")
    var mode: RepeatModeOption

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.setRepeatMode(mode.repeatMode)
        return .result()
    }
}

struct ToggleFavoriteIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Favorite for Current Track"
    static var description = IntentDescription("Favorites or unfavorites the current track in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AutomationManager.shared.toggleFavoriteCurrent()
        return .result()
    }
}

// MARK: - Query

struct CurrentTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Current Track"
    static var description = IntentDescription("Returns the track currently playing in Petrichor.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TrackEntity?> {
        .result(value: AutomationManager.shared.nowPlayingSnapshot().map(TrackEntity.init(snapshot:)))
    }
}
