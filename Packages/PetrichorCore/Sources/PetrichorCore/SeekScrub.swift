//
// SeekScrub
//
// Pure seek math for the progress slider, shared by the macOS main player bar
// and the iOS Now Playing progress bars: a drag/tap position maps onto a
// clamped playhead time, and the playhead maps back onto a fill fraction.
//

import Foundation

public enum SeekScrub {
    private static func sanitizedDuration(_ seconds: Double) -> Double {
        seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    /// Playhead time (seconds) for a horizontal drag/tap position within a
    /// track `width` points wide. The position is clamped to the track bounds,
    /// and non-finite or negative durations sanitize to zero.
    public static func seekTime(position: Double, width: Double, duration: Double) -> Double {
        let fraction = width > 0 ? min(1, max(0, position / width)) : 0
        return sanitizedDuration(duration) * fraction
    }

    /// A drag moves relative to the playhead, regardless of where the finger lands.
    public static func dragTime(startTime: Double, translation: Double, width: Double, duration: Double) -> Double {
        let duration = sanitizedDuration(duration)
        guard duration > 0, width > 0, width.isFinite,
              startTime.isFinite, translation.isFinite else { return 0 }
        return seekTime(position: startTime / duration * width + translation, width: width, duration: duration)
    }

    /// Fill fraction of the progress track: the scrub time while the user is
    /// dragging, otherwise the current playhead time. Zero when there is no
    /// track or the duration is not positive.
    public static func fillFraction(currentTime: Double, duration: Double, scrubbing: Bool, scrubTime: Double) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, (scrubbing ? scrubTime : currentTime) / duration))
    }

    /// Whether a playhead move is one ordinary playback sample: forward, by
    /// about one sampling interval. Only such moves tween; a seek, a skip or a
    /// new track jumps, so the bar never slides back across the track while
    /// the times under it already show the new position.
    public static func isPlaybackTick(from oldTime: Double, to newTime: Double, sampleInterval: Double) -> Bool {
        newTime >= oldTime && newTime - oldTime <= sampleInterval * 2
    }
}
