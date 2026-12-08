//
// InterruptionResume
//
// Whether playback resumes when an audio interruption (a call, Siri, an
// alarm) ends. Pure state, so the decision is tested on every order of
// notifications the system can post, not only the one a device happens to
// produce. `AudioSessionController` feeds it the notifications.
//

public struct InterruptionResume: Equatable, Sendable {
    /// Between a `began` and its `ended`.
    public private(set) var isInterrupted = false
    /// The app meant to be playing when the current interruption began.
    public private(set) var resumesOnEnd = false

    public init() {}

    /// An interruption began. The system has already paused the player, so
    /// `wantsPlayback` is the app's own intent, not the player's state. Only
    /// the first `began` of an interruption counts: iOS can post it twice for
    /// one call (2026-11-10), and the second one reads the app's own pause
    /// for the first, which used to cancel the resume.
    public mutating func began(wantsPlayback: Bool) {
        guard !isInterrupted else { return }
        isInterrupted = true
        resumesOnEnd = wantsPlayback
    }

    /// The interruption ended. Returns whether to resume: only when the
    /// system allows it and the app was playing when it began.
    public mutating func ended(shouldResume: Bool) -> Bool {
        defer { reset() }
        return shouldResume && resumesOnEnd
    }

    /// The sound would now come out of the phone itself (headphones gone):
    /// the end of a call must not resume through the speaker.
    public mutating func outputMovedToPhone() {
        resumesOnEnd = false
    }

    /// The user started playback: whatever interruption was open is over,
    /// even one whose `ended` the system never posted.
    public mutating func reset() {
        isInterrupted = false
        resumesOnEnd = false
    }
}
