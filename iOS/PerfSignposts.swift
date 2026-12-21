//
// PerfSignposts (iOS)
//
// Points-of-Interest intervals that the CI benchmark reads through
// `XCTOSSignpostMetric` (Tests/PetrichoriOSUITests/PerformanceUITests.swift).
// Launch already marks "Prepare Home" in `PetrichorApp`; this file adds the
// interactions the benchmark measures that have no system signpost of their
// own. Signposts cost nothing when no one is recording, so they ship in
// Release too and Instruments shows the same intervals on a device.
//

import OSLog
#if DEBUG
import QuartzCore
import UIKit
#endif

@MainActor
enum PerfSignposts {
    nonisolated static let subsystem = "org.Petrichor.ios"
    nonisolated static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    /// "Open Now Playing": from the moment the player is asked for (tap or
    /// swipe on the mini player) to the first frame the presented player
    /// commits. `onAppear` runs inside the transaction that builds that frame,
    /// so the end is posted one main-queue turn later, after the commit.
    nonisolated static let openNowPlaying: StaticString = "Open Now Playing"
    private static var openNowPlayingState: OSSignpostIntervalState?

    static func beginOpenNowPlaying() {
        guard openNowPlayingState == nil else { return }
        openNowPlayingState = signposter.beginInterval(openNowPlaying)
    }

    static func endOpenNowPlaying() {
        guard let state = openNowPlayingState else { return }
        openNowPlayingState = nil
        DispatchQueue.main.async {
            signposter.endInterval(openNowPlaying, state)
        }
    }

    /// "Switch Tab": from tab-bar selection change to the first committed
    /// frame of the newly selected tab.
    nonisolated static let switchTab: StaticString = "Switch Tab"
    private static var switchTabState: OSSignpostIntervalState?

    static func beginSwitchTab() {
        if let previous = switchTabState {
            signposter.endInterval(switchTab, previous)
        }
        let state = signposter.beginInterval(switchTab)
        switchTabState = state
        DispatchQueue.main.async {
            guard switchTabState != nil else { return }
            switchTabState = nil
            signposter.endInterval(switchTab, state)
        }
    }

    /// "Open Playlist": from PlaylistDetailScreen appearance to one main-queue
    /// turn after track rows are committed.
    nonisolated static let openPlaylist: StaticString = "Open Playlist"
    private static var openPlaylistState: OSSignpostIntervalState?

    static func beginOpenPlaylist() {
        if let previous = openPlaylistState {
            signposter.endInterval(openPlaylist, previous)
        }
        openPlaylistState = signposter.beginInterval(openPlaylist)
    }

    static func endOpenPlaylist() {
        guard let state = openPlaylistState else { return }
        openPlaylistState = nil
        DispatchQueue.main.async {
            signposter.endInterval(openPlaylist, state)
        }
    }

    static func startTelemetry() {
        PerfMetricKit.shared.start()
    }
}

#if DEBUG
/// Lightweight opt-in frame-hitch monitor for physical devices where Instruments
/// cannot attach (e.g., iOS 27 beta with Xcode 26.6). Inactive unless launched
/// with `--perf-frame-telemetry` or `UserDefaults` key `perfFrameTelemetry`.
@MainActor
final class PerfFrameMonitor {
    static let shared = PerfFrameMonitor()

    private static let logger = os.Logger(subsystem: PerfSignposts.subsystem, category: "PerfFrames")
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frameCount = 0
    private var hitchCount = 0
    private var severeHitchCount = 0
    private var hitchDurationMs = 0.0
    private var worstFrameMs = 0.0

    static func startIfEnabled() {
        let enabled = ProcessInfo.processInfo.arguments.contains("--perf-frame-telemetry")
            || UserDefaults.standard.bool(forKey: "perfFrameTelemetry")
        guard enabled else { return }
        shared.start()
    }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc
    private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastTimestamp = now }
        guard lastTimestamp > 0 else {
            windowStart = now
            return
        }
        let deltaMs = (now - lastTimestamp) * 1000.0
        // Ignore idle gaps when the app was backgrounded or static > 250 ms.
        guard deltaMs < 250 else { return }
        let targetMs = max(8.33, (link.targetTimestamp - now) * 1000.0)
        recordFrame(deltaMs: deltaMs, targetMs: targetMs)
        flushWindowIfNeeded(at: now)
    }

    private func recordFrame(deltaMs: Double, targetMs: Double) {
        frameCount += 1
        if deltaMs > worstFrameMs { worstFrameMs = deltaMs }
        if deltaMs > targetMs * 1.5 {
            hitchCount += 1
            hitchDurationMs += max(0, deltaMs - targetMs)
        }
        if deltaMs > 24.0 {
            severeHitchCount += 1
        }
    }

    private func flushWindowIfNeeded(at now: CFTimeInterval) {
        let elapsed = now - windowStart
        guard elapsed >= 5.0 else { return }
        let ratio = elapsed > 0 ? hitchDurationMs / elapsed : 0
        if hitchCount > 0 {
            let worst = String(format: "%.1f", self.worstFrameMs)
            let hitchRatio = String(format: "%.1f", ratio)
            let summary = "PerfFrames 5s: frames=\(self.frameCount) hitches=\(self.hitchCount) "
                + "severe=\(self.severeHitchCount) worst=\(worst)ms ratio=\(hitchRatio)ms/s"
            Self.logger.notice("\(summary, privacy: .public)")
        }
        windowStart = now
        frameCount = 0
        hitchCount = 0
        severeHitchCount = 0
        hitchDurationMs = 0
        worstFrameMs = 0
    }
}
#endif
